defmodule AshStoreroom.Webhooks.Worker do
  @moduledoc false
  # Runs one webhook's action.

  use Oban.Worker, max_attempts: 10

  alias Ash.Resource.Info, as: ResourceInfo
  alias AshStoreroom.{Actor, Error, Failure, Lock, Tokens}
  alias AshStoreroom.Store.Info, as: StoreInfo
  alias AshStoreroom.Store.Internal
  alias AshStoreroom.Webhooks.{Info, Shape}

  require Logger

  @not_current "the store does not have the app, or signed in after it"

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"webhooks" => name} = args} = job) do
    webhooks = from_name!(name)

    webhook = %{
      app: Info.webhooks_app!(webhooks),
      route: Info.route(webhooks, args["topic"]),
      topic: args["topic"],
      shop: args["shop_domain"],
      payload: args["payload"],
      triggered_at: parse(args["triggered_at"]),
      store_in_body?: args["store_in_body"]
    }

    fn -> handle(webhook) end |> Failure.catch_raise() |> finish(webhook, job)
  end

  @doc false
  # Finds the module a job's arguments name.
  def from_name!(name) do
    webhooks = Module.safe_concat([name])

    if Spark.Dsl.is?(webhooks, AshStoreroom.Webhooks),
      do: webhooks,
      else: raise(ArgumentError, "#{name} does not use AshStoreroom.Webhooks")
  end

  defp parse(nil), do: nil

  defp parse(value) do
    {:ok, at, _offset} = DateTime.from_iso8601(value)
    at
  end

  # The app dropped the topic while this waited. Another try finds nothing new.
  defp handle(%{route: nil, topic: topic}) when topic != "app/uninstalled",
    do: {:cancel, "no action for #{topic} any more"}

  # The store's lock keeps a sign-in from finishing between the check and the
  # work.
  defp handle(%{topic: "app/uninstalled"} = webhook) do
    in_lock(webhook, fn store ->
      if store && StoreInfo.installed?(store) &&
           not Tokens.before_sign_in?(store, webhook.triggered_at),
         do: uninstall(webhook, store),
         else: skip(webhook, @not_current)
    end)
  end

  defp handle(%{topic: "shop/redact"} = webhook) do
    in_lock(webhook, fn store ->
      if store && StoreInfo.installed?(store),
        do: keep_store(webhook),
        else: run(webhook, store)
    end)
  end

  defp handle(webhook) do
    with {:ok, store} <- fetch(webhook) do
      if webhook.topic in Shape.privacy_topics() or current?(store, webhook),
        do: run(webhook, store),
        else: skip(webhook, @not_current)
    end
  end

  # Either the store came back, or its uninstall webhook never arrived.
  defp keep_store(webhook) do
    Logger.warning(
      "Shopify asks to erase #{webhook.shop}, and the app counts it as installed. " <>
        "Nothing was erased. If it does not have the app, call AshStoreroom.uninstall/3 " <>
        "and erase its data"
    )
  end

  defp uninstall(webhook, store) do
    with :ok <- run(webhook, store),
         {:ok, _store} <- Tokens.uninstall(webhook.app, webhook.shop, at(webhook)),
         do: :ok
  end

  defp in_lock(webhook, fun) do
    Lock.run(webhook.app, webhook.shop, fn ->
      with {:ok, store} <- fetch(webhook), :ok <- fun.(store), do: {:done, :ok}
    end)
  end

  defp fetch(webhook) do
    case Tokens.fetch_locked(webhook.app, webhook.shop) do
      {:error, %Error{reason: :not_installed}} -> {:ok, nil}
      result -> result
    end
  end

  defp current?(nil, _webhook), do: false

  defp current?(store, webhook),
    do: StoreInfo.installed?(store) and not Tokens.stale?(store, webhook.triggered_at)

  defp at(webhook), do: webhook.triggered_at || DateTime.utc_now()

  defp skip(webhook, why) do
    Logger.info("Skipped #{webhook.topic} for #{webhook.shop}: #{why}")
    :ok
  end

  defp run(%{route: nil}, _store), do: :ok

  defp run(%{route: route} = webhook, store) do
    action = ResourceInfo.action(route.resource, route.action)

    opts = [
      actor: Actor.new(webhook.app, webhook.shop, store),
      tenant: store && StoreInfo.tenant(store),
      authorize?: true,
      context: Internal.context(app: webhook.app, shop_domain: webhook.shop)
    ]

    input = input(webhook, store, action)

    case action.type do
      :create ->
        route.resource |> Ash.Changeset.for_create(action.name, input, opts) |> Ash.create()

      :action ->
        route.resource |> Ash.ActionInput.for_action(action.name, input, opts) |> Ash.run_action()
    end
    |> case do
      {:error, error} -> {:error, error}
      _ok -> :ok
    end
  end

  defp input(webhook, store, action) do
    names = Enum.map(action.arguments, & &1.name) ++ List.wrap(Map.get(action, :accept))

    Map.take(
      %{
        payload: webhook.payload,
        topic: webhook.topic,
        shop_domain: webhook.shop,
        triggered_at: webhook.triggered_at,
        stale?: store != nil and Tokens.stale?(store, webhook.triggered_at),
        store_in_body?: webhook.store_in_body?
      },
      names
    )
  end

  defp finish(:ok, _webhook, _job), do: :ok
  defp finish({:cancel, reason}, _webhook, _job), do: {:cancel, reason}

  # The app's own work failed every time. The store has still removed the app,
  # and `shop/redact` two days later must find it uninstalled.
  defp finish({:error, error}, %{topic: "app/uninstalled"} = webhook, %{
         attempt: attempt,
         max_attempts: max
       })
       when attempt >= max do
    Tokens.uninstall(webhook.app, webhook.shop, at(webhook))
    {:error, Failure.describe(error)}
  end

  defp finish({:error, error}, _webhook, _job), do: {:error, Failure.describe(error)}
end
