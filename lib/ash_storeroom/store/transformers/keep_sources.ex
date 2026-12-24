defmodule AshStoreroom.Store.Transformers.KeepSources do
  @moduledoc false
  # AshCloak replaces a key's attribute and does not carry over its `source`,
  # the column name of a table that was there before.

  use Spark.Dsl.Transformer

  alias Ash.Resource.Info
  alias Spark.Dsl.Transformer

  @encrypted %{
    access_token: :encrypted_access_token,
    refresh_token: :encrypted_refresh_token
  }

  @impl true
  def after?(AshCloak.Transformers.SetupEncryption), do: true
  def after?(_transformer), do: false

  @impl true
  def transform(dsl) do
    {:ok,
     dsl
     |> Transformer.get_persisted(:ash_storeroom_sources, %{})
     |> Enum.reduce(dsl, fn {name, source}, dsl ->
       name = @encrypted[name]
       attribute = Info.attribute(dsl, name)

       Transformer.replace_entity(
         dsl,
         [:attributes],
         %{attribute | source: source},
         &(&1.name == name)
       )
     end)}
  end
end
