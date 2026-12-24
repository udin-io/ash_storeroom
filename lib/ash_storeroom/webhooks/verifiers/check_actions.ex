defmodule AshStoreroom.Webhooks.Verifiers.CheckActions do
  @moduledoc false
  use Spark.Dsl.Verifier

  alias Ash.Resource.Info
  alias Spark.Dsl.Verifier
  alias Spark.Error.DslError

  @impl true
  def verify(dsl) do
    dsl
    |> Verifier.get_entities([:webhooks])
    |> Enum.reject(&runs?/1)
    |> case do
      [] ->
        :ok

      [route | _] ->
        {:error,
         DslError.exception(
           module: Verifier.get_persisted(dsl, :module),
           path: [:webhooks, route.topic],
           message:
             "#{inspect(route.resource)} has no create action or generic action named " <>
               inspect(route.action)
         )}
    end
  end

  defp runs?(%{resource: resource, action: name}) do
    Info.resource?(resource) and
      match?(%{type: type} when type in [:create, :action], Info.action(resource, name))
  end
end
