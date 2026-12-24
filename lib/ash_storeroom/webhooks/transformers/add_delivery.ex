defmodule AshStoreroom.Webhooks.Transformers.AddDelivery do
  @moduledoc false
  use Spark.Dsl.Transformer

  alias Ash.Resource.Builder
  alias Ash.Resource.Info
  alias AshStoreroom.PrivateActions
  alias AshStoreroom.Webhooks.Changes.InsertJob
  alias Spark.Dsl.Transformer

  @attributes [
    {:webhook_id, :string, allow_nil?: false, public?: true},
    {:topic, :string, allow_nil?: false, public?: true},
    {:shop_domain, :string, allow_nil?: false, public?: true},
    {:triggered_at, :utc_datetime_usec, public?: true}
  ]

  @impl true
  def before?(_transformer), do: true

  @impl true
  def transform(dsl) do
    with :ok <- PrivateActions.check_resource(dsl),
         {:ok, dsl} <- add_id(dsl),
         {:ok, dsl} <- add_attributes(dsl),
         {:ok, dsl} <- Builder.add_new_create_timestamp(dsl, :inserted_at, public?: true),
         {:ok, dsl} <- Builder.add_new_identity(dsl, :unique_webhook_id, [:webhook_id]),
         {:ok, dsl} <- add_record(dsl),
         {:ok, dsl} <- Builder.add_action(dsl, :read, :storeroom_read, []),
         {:ok, dsl} <- Builder.add_action(dsl, :destroy, :prune, []),
         {:ok, dsl} <- add_index(dsl) do
      PrivateActions.add_policies(dsl, [:record, :prune, :storeroom_read])
    end
  end

  defp add_id(dsl) do
    if Enum.any?(Info.attributes(dsl), & &1.primary_key?),
      do: {:ok, dsl},
      else: Builder.add_attribute(dsl, :id, :uuid, id_options())
  end

  defp id_options do
    [
      primary_key?: true,
      allow_nil?: false,
      writable?: false,
      public?: true,
      default: &Ash.UUID.generate/0
    ]
  end

  defp add_attributes(dsl) do
    Enum.reduce(@attributes, {:ok, dsl}, fn {name, type, opts}, {:ok, dsl} ->
      Builder.add_new_attribute(dsl, name, type, opts)
    end)
  end

  # A webhook id that is already there inserts nothing and returns a stale
  # record error, so the job after it is not inserted either.
  defp add_record(dsl) do
    with {:ok, change} <- Builder.build_action_change({InsertJob, []}) do
      Builder.add_action(dsl, :create, :record,
        accept: Enum.map(@attributes, &elem(&1, 0)),
        upsert?: true,
        upsert_identity: :unique_webhook_id,
        upsert_fields: [:topic],
        upsert_condition: false,
        changes: [change]
      )
    end
  end

  # The daily job deletes by age.
  defp add_index(dsl) do
    with {:ok, index} <-
           Transformer.build_entity(AshPostgres.DataLayer, [:postgres, :custom_indexes], :index,
             fields: [:inserted_at]
           ) do
      {:ok, Transformer.add_entity(dsl, [:postgres, :custom_indexes], index)}
    end
  end
end
