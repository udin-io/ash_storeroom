defmodule AshStoreroom.Tokens do
  @moduledoc false
  # Everything that reads or changes a store's keys. Each change happens under
  # the store's lock, on a row read again inside it.

  alias AshStoreroom.{Actor, App, Domain, Error, IdToken, Keys, Lock, TokenExchange}
  alias AshStoreroom.Store.{Info, Internal}

  require Ash.Query
  require Logger

  # A key with less than this left is renewed before use, so it does not end
  # in the middle of the caller's work.
  @margin 300
  # A sign-in fetches new keys when the refresh token has less than this left.
  @refresh_margin 86_400

  @doc "Reads the store's row, installed or not, without its keys."
  def fetch(app, shop, opts \\ []) do
    with {:ok, shop} <- Domain.normalize(shop) do
      app
      |> App.store!()
      |> Ash.Query.for_read(:storeroom_read, %{}, action_opts(app, shop, []))
      |> Ash.Query.filter(shop_domain == ^shop)
      |> Ash.Query.load(Keyword.get(opts, :load, []))
      |> lock_row(opts[:row_lock])
      |> Ash.read_one()
      |> case do
        {:ok, nil} -> {:error, %Error{reason: :not_installed, shop: shop}}
        result -> result
      end
    end
  end

  defp lock_row(query, nil), do: query
  defp lock_row(query, type), do: Ash.Query.lock(query, type)

  @doc """
  Reads the store's row from the database the app writes to. An app may send
  its reads to a replica that is behind, and Ash never does that for a read
  with a row lock. This lock stops nobody else from writing to the row.
  """
  def fetch_locked(app, shop), do: fetch(app, shop, row_lock: "FOR KEY SHARE")

  @doc "Like `fetch/3`, but only for a store that has the app now."
  def fetch_installed(app, shop, opts \\ []) do
    with {:ok, store} <- fetch(app, shop, opts) do
      if Info.installed?(store),
        do: {:ok, store},
        else: {:error, %Error{reason: :not_installed, shop: store.shop_domain}}
    end
  end

  @doc """
  The addresses of the installed stores whose keys can be renewed, or only
  those whose refresh token ends before `:ends_before`.
  """
  def installed(app, opts \\ []) do
    resource = App.store!(app)
    statuses = Info.storeroom_installed_statuses!(resource)

    query =
      resource
      |> Ash.Query.for_read(:storeroom_read, %{}, action_opts(app, nil, []))
      |> Ash.Query.filter(status in ^statuses and is_nil(needs_reopen_at))
      |> Ash.Query.select([:shop_domain])

    query =
      case opts[:ends_before] do
        nil ->
          query

        time ->
          Ash.Query.filter(
            query,
            is_nil(refresh_token_expires_at) or refresh_token_expires_at < ^time
          )
      end

    query |> Ash.read!() |> Enum.map(& &1.shop_domain)
  end

  @doc "A key that works for the next few minutes, renewed first when needed."
  def fresh(app, shop), do: usable(app, shop, &usable?/1)

  @doc "A key other than `refused`, which Shopify just answered with a 401."
  def replace(app, shop, refused) do
    usable(app, shop, &(usable?(&1) and &1.access_token != refused))
  end

  defp usable(app, shop, usable?) do
    with {:ok, store} <- fetch_with_keys(app, shop) do
      if usable?.(store),
        do: {:ok, store.access_token},
        else: renew(app, store.shop_domain, usable?)
    end
  end

  @doc """
  Renews the store's keys and returns the access token, unless `current?`
  says the row, read again under the lock, needs no renewal.
  """
  def renew(app, shop, current?) do
    Lock.run(app, shop, fn ->
      with {:ok, store} <- done_on_error(fetch_with_keys(app, shop, row_lock: "FOR KEY SHARE")),
           :renew <- unless_current(store, current?) do
        renew_locked(app, store)
      end
    end)
  end

  defp unless_current(store, current?), do: if(current?.(store), do: done(store), else: :renew)

  # An error before the first write has nothing to undo.
  defp done_on_error({:ok, result}), do: {:ok, result}
  defp done_on_error(error), do: {:done, error}

  defp done(store), do: {:done, {:ok, store.access_token}}

  # No renewal is possible, and asking Shopify again would not help.
  defp renew_locked(_app, %{needs_reopen_at: %DateTime{}} = store), do: {:done, reopen(store)}

  defp renew_locked(app, %{refresh_token: refresh_token} = store)
       when not is_binary(refresh_token) or refresh_token == "",
       do: require_reopen(app, store)

  defp renew_locked(app, store) do
    case TokenExchange.refresh(app, store.shop_domain, store.refresh_token) do
      {:ok, keys} -> save(app, store, keys)
      {:error, %Error{reason: :needs_reopen}} -> require_reopen(app, store)
      error -> {:done, error}
    end
  end

  defp save(app, store, keys) do
    with {:ok, _store} <- update(app, store, :store_tokens, keys: keys) do
      {:done, {:ok, keys.access_token}}
    end
  end

  defp require_reopen(app, store) do
    Logger.warning("#{store.shop_domain} gets new keys when someone opens the app")

    with {:ok, _store} <- update(app, store, :require_reopen, at: DateTime.utc_now()) do
      {:done, reopen(store)}
    end
  end

  defp reopen(store), do: {:error, %Error{reason: :needs_reopen, shop: store.shop_domain}}

  @doc "See `AshStoreroom.install/4`."
  def install(app, id_token, input, opts) do
    with {:ok, %IdToken{shop: shop, staff_id: staff_id}} <- IdToken.verify(app, id_token),
         {:sign_in, _} <- live(app, shop) do
      opts = Keyword.put_new(opts, :actor, Actor.new(app, shop, nil, staff_id))
      fetch_keys = fn -> TokenExchange.exchange(app, shop, id_token) end
      sign_in(app, shop, fetch_keys, input, opts, &live?/1)
    end
  end

  defp live(app, shop) do
    case fetch_installed(app, shop) do
      {:ok, store} -> if live?(store), do: {:ok, store}, else: {:sign_in, store}
      _ -> {:sign_in, nil}
    end
  end

  @doc "See `AshStoreroom.store_tokens/5`."
  def store_tokens(app, shop, fetch_keys, input, opts) do
    with {:ok, shop} <- Domain.normalize(shop) do
      sign_in(app, shop, fn -> read_keys(shop, fetch_keys) end, input, opts, fn _ -> false end)
    end
  end

  defp read_keys(shop, fetch_keys) do
    asked_at = DateTime.utc_now()

    with {:ok, body} <- fetch_keys.(),
         {:error, error} <- Keys.from_response(body, asked_at) do
      {:error, %{error | shop: shop}}
    end
  end

  defp sign_in(app, shop, fetch_keys, input, opts, live?) do
    Lock.run(app, shop, fn ->
      # The time from before Shopify's answer: an uninstall Shopify sent before
      # it belongs to an earlier install.
      at = DateTime.utc_now()

      with {:ok, previous} <- done_on_error(fetch_previous(app, shop, "FOR KEY SHARE")),
           :sign_in <- unless_live(previous, live?),
           {:ok, keys} <- done_on_error(fetch_keys.()),
           # Read again, because the app may have changed the row while Shopify
           # answered, and locked, so it cannot change it before the save.
           {:ok, previous} <- done_on_error(fetch_previous(app, shop, :for_update)) do
        app
        |> create(shop, input, opts, keys: keys, at: at, previous: previous)
        |> keep()
      end
    end)
  end

  # Another process signed the store in while this one waited for the lock.
  defp unless_live(store, live?),
    do: if(live?(store, live?), do: {:done, {:ok, store}}, else: :sign_in)

  defp live?(nil, _live?), do: false
  defp live?(store, live?), do: Info.installed?(store) and live?.(store)

  defp keep({:ok, store}), do: {:done, {:ok, store}}
  defp keep(error), do: error

  defp fetch_previous(app, shop, row_lock) do
    case fetch(app, shop, row_lock: row_lock) do
      {:error, %Error{reason: :not_installed}} -> {:ok, nil}
      result -> result
    end
  end

  @doc "See `AshStoreroom.uninstall/3`."
  def uninstall(app, shop, at) do
    with {:ok, shop} <- Domain.normalize(shop),
         do: Lock.run(app, shop, fn -> uninstall_locked(app, fetch_locked(app, shop), at) end)
  end

  defp uninstall_locked(app, {:ok, store}, at) do
    if Info.installed?(store) and not before_sign_in?(store, at),
      do: app |> update(store, :uninstall, at: at) |> keep(),
      else: {:done, {:ok, store}}
  end

  defp uninstall_locked(_app, error, _at), do: {:done, error}

  @doc "Whether something Shopify sent at `at` is about an earlier install."
  def stale?(store, at), do: before?(at, store.installed_at)

  @doc """
  Whether the store signed in after `at`. An uninstall from before that is
  over: Shopify gave out new keys later.
  """
  def before_sign_in?(store, at), do: before?(at, store.signed_in_at || store.installed_at)

  defp before?(%DateTime{} = at, %DateTime{} = then), do: DateTime.before?(at, then)
  defp before?(_at, _then), do: false

  defp create(app, shop, input, opts, internal) do
    app
    |> App.store!()
    |> Ash.Changeset.for_create(:install, input, action_opts(app, shop, internal, opts))
    |> Ash.create()
  end

  defp update(app, store, action, internal) do
    store
    |> Ash.Changeset.for_update(action, %{}, action_opts(app, store.shop_domain, internal))
    |> Ash.update()
  end

  defp action_opts(app, shop, internal, opts \\ []) do
    context =
      Internal.context([app: app, shop_domain: shop] ++ internal)
      |> Map.merge(Map.drop(Map.new(opts[:context] || %{}), [:private]))

    opts
    |> Keyword.take([:actor, :tenant])
    |> Keyword.put_new(:actor, Actor.new(app, shop, nil))
    |> Keyword.merge(authorize?: true, context: context)
  end

  defp fetch_with_keys(app, shop, opts \\ []),
    do: fetch_installed(app, shop, [load: [:access_token, :refresh_token]] ++ opts)

  # A key with no end date counts as ended: Shopify ends every key it issues
  # to an app that asks for a refresh token.
  defp usable?(%{
         needs_reopen_at: nil,
         access_token: token,
         access_token_expires_at: %DateTime{} = ends_at
       })
       when is_binary(token) and token != "",
       do: left(ends_at) > @margin

  defp usable?(_store), do: false

  defp live?(%{needs_reopen_at: nil, refresh_token_expires_at: %DateTime{} = ends_at}),
    do: left(ends_at) > @refresh_margin

  defp live?(_store), do: false

  defp left(ends_at), do: DateTime.diff(ends_at, DateTime.utc_now())
end
