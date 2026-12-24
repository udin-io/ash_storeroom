defmodule AshStoreroom.PrivateActions do
  @moduledoc false
  # What the library's two resource extensions share: the checks on the
  # resource, and the policies that keep an action for the library alone.
  #
  # The checks run in a transformer and not in a verifier, because Spark only
  # warns when a verifier fails.

  alias Ash.Policy.Check
  alias Spark.Dsl.Transformer
  alias Spark.Error.DslError

  def check_resource(dsl) do
    cond do
      Ash.Policy.Authorizer not in Transformer.get_persisted(dsl, :authorizers, []) ->
        error(dsl, [:policies], """
        the resource needs `authorizers: [Ash.Policy.Authorizer]`. Without it, anyone could run \
        the actions the library adds.
        """)

      Transformer.get_persisted(dsl, :data_layer) != AshPostgres.DataLayer ->
        error(dsl, [:data_layer], """
        the resource needs `data_layer: AshPostgres.DataLayer`. The library uses Postgres locks \
        and transactions.
        """)

      true ->
        :ok
    end
  end

  # The bypass lets the library through, and the policy after it refuses
  # everyone else. Both come before the app's own policies, so no bypass of
  # the app opens these actions.
  def add_policies(dsl, actions) do
    condition = [{Check.Action, action: actions, access_type: :filter}]

    with {:ok, let_in} <- build_check(:authorize_if, {AshStoreroom.Checks.Internal, []}),
         {:ok, bypass} <-
           Transformer.build_entity(Ash.Policy.Authorizer, [:policies], :bypass,
             condition: condition,
             policies: [let_in]
           ),
         {:ok, refuse} <- build_check(:forbid_if, {Check.Static, result: true}),
         {:ok, policy} <-
           Transformer.build_entity(Ash.Policy.Authorizer, [:policies], :policy,
             condition: condition,
             access_type: :strict,
             policies: [refuse]
           ) do
      {:ok,
       dsl
       |> Transformer.add_entity([:policies], policy)
       |> Transformer.add_entity([:policies], bypass)}
    end
  end

  defp build_check(name, check) do
    Transformer.build_entity(Ash.Policy.Authorizer, [:policies, :policy], name, check: check)
  end

  def error(dsl, path, message) do
    {:error,
     DslError.exception(
       module: Transformer.get_persisted(dsl, :module),
       path: path,
       message: message
     )}
  end
end
