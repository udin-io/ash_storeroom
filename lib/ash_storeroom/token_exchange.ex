defmodule AshStoreroom.TokenExchange do
  @moduledoc false
  # Shopify's token endpoint, per shopify.dev's "Access tokens" page.

  alias AshStoreroom.{App, Client, Connection, Keys}

  # The caller holds a database connection during this call, so its parts add
  # up to less than 10 seconds: 1 to get a pool slot, 2 to connect, 6 for the
  # answer.
  @timeouts [
    pool_timeout: 1_000,
    connect_timeout: 2_000,
    receive_timeout: 6_000,
    request_timeout: 6_000
  ]

  @doc "Trades an ID token for the store's keys."
  def exchange(app, shop, id_token) do
    trade(app, shop, id_token, %{
      requested_token_type: "urn:shopify:params:oauth:token-type:offline-access-token",
      expiring: "1"
    })
  end

  @doc """
  Trades an ID token for the staff member's own key, which Shopify calls an
  online access token. Returns the key in a connection, and when it ends.
  """
  def exchange_online(app, shop, id_token, staff_id) do
    type = "urn:shopify:params:oauth:token-type:online-access-token"

    trade(app, shop, id_token, %{requested_token_type: type}, fn body, asked_at ->
      online_key(app, shop, staff_id, body, asked_at)
    end)
  end

  defp online_key(
         app,
         shop,
         staff_id,
         %{"access_token" => key, "expires_in" => expires_in, "associated_user" => %{"id" => id}},
         asked_at
       )
       when is_binary(key) and key != "" and is_integer(expires_in) and expires_in > 0 and
              is_integer(id) do
    if Integer.to_string(id) == staff_id,
      do: {:ok, {Connection.new(app, shop, key), DateTime.add(asked_at, expires_in, :second)}},
      else: {:error, "a key of another person"}
  end

  defp online_key(_app, _shop, _staff_id, _body, _asked_at),
    do: {:error, "no key of a staff member"}

  defp trade(app, shop, id_token, params, parse \\ &store_keys/2) do
    params =
      Map.merge(params, %{
        grant_type: "urn:ietf:params:oauth:grant-type:token-exchange",
        subject_token: id_token,
        subject_token_type: "urn:ietf:params:oauth:token-type:id_token"
      })

    case post(app, shop, params, parse) do
      # Shopify answers an expired or invalid ID token with 400.
      {:refused, 400, _body} -> Client.failed(%{shop: shop}, :invalid_token, status: 400)
      {:refused, status, _body} -> Client.failed(%{shop: shop}, :http, status: status)
      result -> result
    end
  end

  @doc "Trades a refresh token for the next pair of keys."
  def refresh(app, shop, refresh_token) do
    app
    |> post(shop, %{grant_type: "refresh_token", refresh_token: refresh_token}, &store_keys/2)
    |> case do
      # Shopify names a refresh token it no longer takes `invalid_grant`, and we
      # have known it as `invalid_request`. Any other 401, such as a wrong
      # client secret, may pass, so the keys stay.
      {:refused, 401, %{"error" => name}} when name in ["invalid_grant", "invalid_request"] ->
        Client.failed(%{shop: shop}, :needs_reopen, status: 401)

      {:refused, status, _body} ->
        Client.failed(%{shop: shop}, :http, status: status)

      result ->
        result
    end
  end

  defp post(app, shop, params, parse) do
    settings = App.settings!(app)
    asked_at = DateTime.utc_now()

    form =
      Map.merge(params, %{client_id: settings.client_id, client_secret: settings.client_secret})

    with :ok <- check_secret(settings, shop),
         {:ok, response} <-
           Client.post(
             settings,
             shop,
             "/admin/oauth/access_token",
             [form: form, headers: [{"accept", "application/json"}]] ++ @timeouts
           ) do
      read(response, shop, &parse.(&1, asked_at))
    end
  end

  defp store_keys(body, asked_at) do
    with {:error, _error} <- Keys.from_response(body, asked_at),
         do: {:error, "no pair of keys"}
  end

  defp check_secret(%{client_secret: nil}, shop),
    do: Client.failed(%{shop: shop}, :not_configured)

  defp check_secret(_settings, _shop), do: :ok

  defp read(%{status: 200, body: body}, shop, parse) do
    with {:ok, body} <- Client.decode(%{shop: shop}, body),
         {:error, sent} <- parse.(body) do
      Client.failed(%{shop: shop}, :bad_response, [], "the token endpoint sent #{sent}")
    end
  end

  defp read(%{status: status, body: body}, _shop, _parse) do
    case JSON.decode(body) do
      {:ok, body} -> {:refused, status, body}
      _ -> {:refused, status, nil}
    end
  end
end
