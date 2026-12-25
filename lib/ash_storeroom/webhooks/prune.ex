defmodule AshStoreroom.Webhooks.Prune do
  @moduledoc """
  Deletes the delivery records older than 30 days. Shopify stops repeating a
  webhook long before that. Add it to Oban's cron, once a day:

      {"40 3 * * *", AshStoreroom.Webhooks.Prune, args: %{webhooks: "MyApp.Webhooks"}}
  """

  use Oban.Worker, max_attempts: 3

  alias AshStoreroom.Store.Internal
  alias AshStoreroom.Webhooks.{Info, Worker}

  require Ash.Query

  @days 30
  @batch 5_000

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"webhooks" => name}}) do
    webhooks = Worker.from_name!(name)
    before = DateTime.add(DateTime.utc_now(), -@days, :day)
    delete(webhooks, before)
  end

  # In batches, so no single statement runs into the database's time limit.
  defp delete(webhooks, before) do
    context = Internal.context(app: Info.webhooks_app!(webhooks))

    result =
      webhooks
      |> Info.webhooks_delivery!()
      |> Ash.Query.for_read(:storeroom_read, %{}, authorize?: true, context: context)
      |> Ash.Query.filter(inserted_at < ^before)
      |> Ash.Query.limit(@batch)
      |> Ash.bulk_destroy!(:prune, %{},
        strategy: :atomic,
        authorize?: true,
        return_records?: true,
        context: context
      )

    if length(result.records) == @batch, do: delete(webhooks, before), else: :ok
  end
end
