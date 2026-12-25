defmodule AshStoreroom.Webhooks.Transformers.CheckTopics do
  @moduledoc false
  # A transformer and not a verifier, because Spark only warns when a verifier
  # fails, and Shopify rejects an app that ignores a privacy topic.

  use Spark.Dsl.Transformer

  alias AshStoreroom.Webhooks.Shape
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  @impl true
  def transform(dsl) do
    routes = Transformer.get_entities(dsl, [:webhooks])
    topics = Enum.map(routes, & &1.topic)
    required = Shape.privacy_topics()

    cond do
      (missing = required -- topics) != [] ->
        error(dsl, """
        #{Enum.join(missing, ", ")} has no action. Shopify requires all three privacy topics:

            privacy "#{hd(missing)}", MyApp.Privacy.Request, :my_action
        """)

      (repeated = topics -- Enum.uniq(topics)) != [] ->
        error(dsl, "#{Enum.join(Enum.uniq(repeated), ", ")} has more than one action")

      route = Enum.find(routes, &(not &1.privacy? and &1.topic in required)) ->
        error(dsl, "write `privacy` and not `on` for #{route.topic}")

      true ->
        {:ok, dsl}
    end
  end

  defp error(dsl, message) do
    {:error,
     DslError.exception(
       module: Transformer.get_persisted(dsl, :module),
       path: [:webhooks],
       message: message
     )}
  end
end
