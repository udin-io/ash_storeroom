defmodule AshStoreroom.Store.Transformers.AddStore do
  @moduledoc false
  # Adds the store's attributes, actions and policies. It runs before every
  # other transformer: AshCloak replaces the key attributes with encrypted
  # ones, and Ash fills in defaults on the actions.

  use Spark.Dsl.Transformer

  alias Ash.Resource.Builder
  alias Ash.Resource.Info
  alias AshStoreroom.PrivateActions
  alias AshStoreroom.Store.Changes
  alias Spark.Dsl.Transformer

  @keys [:access_token, :refresh_token]

  # The columns one sign-in overwrites on a store that already has a row.
  @install_fields [
    :encrypted_access_token,
    :encrypted_refresh_token,
    :access_token_expires_at,
    :refresh_token_expires_at,
    :status,
    :installed_at,
    :signed_in_at,
    :uninstalled_at,
    :needs_reopen_at
  ]

  @private_actions [:install, :store_tokens, :uninstall, :require_reopen, :storeroom_read]

  @impl true
  def before?(_transformer), do: true

  @impl true
  def transform(dsl) do
    with :ok <- PrivateActions.check_resource(dsl),
         :ok <- check_encrypted(dsl),
         :ok <- check_tenancy(dsl),
         :ok <- check_status(dsl),
         dsl = keep_sources(dsl),
         {:ok, dsl} <- add_attributes(dsl),
         {:ok, dsl, identity} <- add_identity(dsl),
         {:ok, dsl} <- add_install(dsl, identity),
         {:ok, dsl} <- add_update(dsl, :store_tokens, Changes.StoreTokens),
         {:ok, dsl} <- add_update(dsl, :uninstall, Changes.Uninstall),
         {:ok, dsl} <- add_update(dsl, :require_reopen, Changes.RequireReopen),
         {:ok, dsl} <- Builder.add_new_action(dsl, :read, :storeroom_read, []) do
      PrivateActions.add_policies(dsl, @private_actions)
    end
  end

  # Checks. These are here and not in verifiers, for `PrivateActions`' reason:
  # a store must never compile with a readable key.

  defp check_encrypted(dsl) do
    public = for name <- @keys, attribute = Info.attribute(dsl, name), attribute.public?, do: name

    if public == [] do
      check_cloaked(dsl)
    else
      PrivateActions.error(dsl, [:attributes, hd(public)], """
      #{inspect(hd(public))} is `public?: true`. An API over this resource could then show the key.
      """)
    end
  end

  defp check_cloaked(dsl) do
    encrypted =
      if AshCloak in Transformer.get_persisted(dsl, :extensions, []),
        do: List.wrap(Transformer.get_option(dsl, [:cloak], :attributes)),
        else: []

    case @keys -- encrypted do
      [] ->
        :ok

      missing ->
        PrivateActions.error(dsl, [:cloak, :attributes], """
        #{Enum.map_join(missing, " and ", &inspect/1)} must be encrypted. Add AshCloak to the \
        resource's extensions, and:

            cloak do
              vault MyApp.Vault
              attributes [:access_token, :refresh_token]
            end
        """)
    end
  end

  defp check_tenancy(dsl) do
    case {Info.multitenancy_strategy(dsl), Info.multitenancy_global?(dsl)} do
      {nil, _} ->
        :ok

      {:attribute, true} ->
        :ok

      _ ->
        PrivateActions.error(dsl, [:multitenancy], """
        a webhook names a store before the app knows its tenant, so the resource needs \
        `strategy :attribute` with `global? true`.
        """)
    end
  end

  defp check_status(dsl) do
    case Info.attribute(dsl, :status) do
      %{type: type} when type in [:string, :ci_string, Ash.Type.String, Ash.Type.CiString] ->
        PrivateActions.error(dsl, [:attributes, :status], """
        `status` holds atoms. Use `:atom` or an `Ash.Type.Enum`; both keep text in the column.
        """)

      _ ->
        :ok
    end
  end

  # What it adds

  # For `KeepSources`, which runs once AshCloak has replaced the attributes.
  defp keep_sources(dsl) do
    sources =
      for name <- @keys,
          %{source: source} <- [Info.attribute(dsl, name)],
          source not in [nil, name],
          into: %{},
          do: {name, source}

    Transformer.persist(dsl, :ash_storeroom_sources, sources)
  end

  defp add_attributes(dsl) do
    uninstalled = option(dsl, :uninstalled_status, :uninstalled)

    statuses =
      Enum.uniq(List.wrap(option(dsl, :installed_statuses, [:active])) ++ [uninstalled])

    Enum.reduce_while(
      [
        {:shop_domain, :string,
         allow_nil?: false, public?: true, description: "The store's address"},
        {:access_token, :string, sensitive?: true},
        {:refresh_token, :string, sensitive?: true},
        {:access_token_expires_at, :utc_datetime_usec, []},
        {:refresh_token_expires_at, :utc_datetime_usec, []},
        {:status, :atom, allow_nil?: false, constraints: [one_of: statuses], public?: true},
        {:installed_at, :utc_datetime_usec, public?: true},
        {:signed_in_at, :utc_datetime_usec, public?: true},
        {:uninstalled_at, :utc_datetime_usec, public?: true},
        {:needs_reopen_at, :utc_datetime_usec, public?: true}
      ],
      {:ok, dsl},
      fn {name, type, opts}, {:ok, dsl} ->
        # Not writable, so an action of the app that accepts everything cannot
        # change a store's address or status.
        opts = if name in @keys, do: opts, else: [writable?: false] ++ opts

        case Builder.add_new_attribute(dsl, name, type, opts) do
          {:ok, dsl} -> {:cont, {:ok, dsl}}
          error -> {:halt, error}
        end
      end
    )
  end

  defp add_identity(dsl) do
    all_tenants? = Info.multitenancy_strategy(dsl) != nil

    case Enum.find(Info.identities(dsl), &(&1.keys == [:shop_domain])) do
      nil ->
        with {:ok, dsl} <-
               Builder.add_new_identity(dsl, :unique_shop_domain, [:shop_domain],
                 all_tenants?: all_tenants?
               ) do
          {:ok, dsl, :unique_shop_domain}
        end

      %{all_tenants?: false} = identity when all_tenants? ->
        PrivateActions.error(
          dsl,
          [:identities, identity.name],
          "the identity needs `all_tenants? true`"
        )

      identity ->
        {:ok, dsl, identity.name}
    end
  end

  defp add_install(dsl, identity) do
    with {:ok, dsl} <- Builder.add_new_action(dsl, :create, :install, []),
         {:ok, dsl} <- add_change(dsl, :install, Changes.Install, :store_installed) do
      action = Info.action(dsl, :install)
      accepted = action.accept |> List.wrap() |> Enum.reject(&(&1 == :*))

      {:ok,
       replace(dsl, %{
         action
         | upsert?: true,
           upsert_identity: identity,
           upsert_fields:
             Enum.uniq(@install_fields ++ accepted ++ List.wrap(action.upsert_fields))
       })}
    end
  end

  defp add_update(dsl, name, change) do
    signal = if name == :uninstall, do: :store_uninstalled

    with {:ok, dsl} <- Builder.add_new_action(dsl, :update, name, accept: []),
         {:ok, dsl} <- add_change(dsl, name, change, signal) do
      {:ok, replace(dsl, %{Info.action(dsl, name) | require_atomic?: false})}
    end
  end

  # The library's change comes first, so the app's own changes see its work.
  defp add_change(dsl, name, change, signal) do
    action = Info.action(dsl, name)

    with {:ok, change} <- Builder.build_action_change({change, []}),
         {:ok, emits} <- build_emits(action.type, signal) do
      {:ok, replace(dsl, %{action | changes: [change | emits] ++ action.changes})}
    end
  end

  defp build_emits(_type, nil), do: {:ok, []}

  defp build_emits(type, signal) do
    with {:ok, emit} <-
           Transformer.build_entity(Ash.Resource.Dsl, [:actions, type], :emit,
             signal_module: AshStoreroom.Signals,
             signal: signal,
             dynamic?: true
           ) do
      {:ok, [emit]}
    end
  end

  defp replace(dsl, action) do
    Transformer.replace_entity(dsl, [:actions], action, &(&1.name == action.name))
  end

  defp option(dsl, name, default), do: Transformer.get_option(dsl, [:storeroom], name, default)
end
