defmodule AshStoreroom.Workers.KeepAlive do
  @moduledoc """
  Renews the keys of stores nobody has used for a while.

  A store's refresh token ends 90 days after Shopify issued it. When it ends,
  the app has no key until someone opens it. This job runs once a day and
  renews every installed store whose refresh token ends within 14 days. Add it
  to Oban's cron:

      config :my_app, Oban,
        queues: [default: 10],
        plugins: [
          {Oban.Plugins.Cron,
           crontab: [
             {"20 3 * * *", AshStoreroom.Workers.KeepAlive,
              args: %{app: "MyApp.Storeroom"}, queue: :default}
           ]}
        ]

  The daily job starts one job for each store, in the queue your app's
  settings name. A job's arguments hold the app and the store's address, never
  a key.
  """

  use Oban.Worker, max_attempts: 5

  alias AshStoreroom.{App, Error, Tokens}

  @days 14

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"app" => app, "shop_domain" => shop} = args}) do
    app = App.from_name!(app)
    current? = if args["always"], do: fn _store -> false end, else: &(not due?(&1))

    case Tokens.renew(app, shop, current?) do
      {:ok, _key} -> :ok
      # Only a person can help now: the store gets new keys on its next visit.
      {:error, %Error{reason: reason}} when reason in [:needs_reopen, :not_installed] -> :ok
      {:error, error} -> {:error, error}
    end
  end

  def perform(%Oban.Job{args: %{"app" => app}}) do
    app = App.from_name!(app)
    enqueue(app, Tokens.installed(app, ends_before: due_before()), %{})
  end

  @doc false
  def renew_all(app) do
    enqueue(app, Tokens.installed(app), %{always: true})
  end

  defp enqueue(app, shops, args) do
    settings = App.settings!(app)

    shops
    |> Stream.map(fn shop ->
      new(Map.merge(args, %{app: inspect(app), shop_domain: shop}), queue: settings.queue)
    end)
    |> Stream.chunk_every(500)
    |> Enum.each(&Oban.insert_all(settings.oban, &1))
  end

  defp due?(%{refresh_token_expires_at: %DateTime{} = ends_at}),
    do: DateTime.before?(ends_at, due_before())

  defp due?(_store), do: true

  defp due_before, do: DateTime.add(DateTime.utc_now(), @days, :day)
end
