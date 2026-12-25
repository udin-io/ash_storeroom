defmodule AshStoreroom.Staff do
  @moduledoc false
  # A call with the staff member's own key. The key is in this process for the
  # time of the call and nowhere else, and no failure here tries the store's
  # key instead.

  alias AshStoreroom.{Actor, Client, Connection, Error, Failure, IdToken, TokenExchange, Tokens}
  alias AshStoreroom.Store.Info

  @doc "Runs a document with the key Shopify gives for the person's ID token."
  # A key you hold yourself has no store row to compare the actor with.
  def query(%Connection{}, _staff, _query, _opts),
    do: raise(ArgumentError, ":as_staff needs a row of your store resource")

  def query(%resource{shop_domain: shop}, {%Actor{} = actor, id_token}, query, opts) do
    opts = Client.options!(opts)
    app = Info.storeroom_app!(resource)

    with {:ok, verified} <- check(app, shop, actor, id_token),
         {:ok, _store} <- Tokens.fetch_installed(app, shop) do
      hide_crash(fn -> trade_and_query(app, verified, id_token, query, opts) end)
    end
  end

  # A fixed message, because the value may hold the token in another shape.
  def query(_store, _staff, _query, _opts),
    do: raise(ArgumentError, ":as_staff is {actor, id_token}, with the page's `@current_actor`")

  defp check(app, shop, %Actor{app: app, shop_domain: shop} = actor, id_token),
    do: IdToken.verify_person(app, id_token, shop, actor.staff_id)

  defp check(_app, shop, _actor, _id_token),
    do: {:error, %Error{reason: :invalid_token, shop: shop}}

  defp trade_and_query(app, verified, id_token, query, opts) do
    with {:ok, {connection, key_ends_at}} <-
           TokenExchange.exchange_online(app, verified.shop, id_token, verified.staff_id) do
      ends_at = Enum.min([key_ends_at, verified.expires_at], DateTime)
      connection |> Client.query(query, opts, ends_at) |> read_refusal()
    end
  end

  # Shopify's words for a person who may not do this.
  defp read_refusal({:error, %Error{reason: :graphql, codes: codes} = error}) do
    if "ACCESS_DENIED" in codes,
      do: {:error, %{error | reason: :forbidden}},
      else: {:error, error}
  end

  defp read_refusal(result), do: result

  # What the HTTP client raises can quote the request, and with it the key.
  defp hide_crash(fun) do
    case Failure.catch_raise(fn -> {:done, fun.()} end) do
      {:done, result} -> result
      {:error, crash} -> raise "a call with a staff member's key: #{Failure.describe(crash)}"
    end
  end
end
