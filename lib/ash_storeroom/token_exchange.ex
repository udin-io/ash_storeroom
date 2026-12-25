defmodule AshStoreroom.TokenExchange do
  @moduledoc false
  # Shopify's token endpoint, per shopify.dev's "Access tokens" page.

  alias AshStoreroom.{App, Client, Keys}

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
    app
    |> post(shop, %{
      grant_type: "urn:ietf:params:oauth:grant-type:token-exchange",
      subject_token: id_token,
      subject_token_type: "urn:ietf:params:oauth:token-type:id_token",
      requested_token_type: "urn:shopify:params:oauth:token-type:offline-access-token",
      expiring: "1"
    })
    |> case do
      # Shopify answers an expired or invalid ID token with 400.
      {:refused, 400, _body} -> Client.failed(%{shop: shop}, :invalid_token, status: 400)
      {:refused, status, _body} -> Client.failed(%{shop: shop}, :http, status: status)
      result -> result
    end
  end

  @doc "Trades a refresh token for the next pair of keys."
  def refresh(app, shop, refresh_token) do
    app
    |> post(shop, %{grant_type: "refresh_token", refresh_token: refresh_token})
    |> case do
      # Shopify names a refresh token it no longer takes `invalid_request`. Any
      # other 401, such as a wrong client secret, may pass, so the keys stay.
      {:refused, 401, %{"error" => "invalid_request"}} ->
        Client.failed(%{shop: shop}, :needs_reopen, status: 401)

      {:refused, status, _body} ->
        Client.failed(%{shop: shop}, :http, status: status)

      result ->
        result
    end
  end

  defp post(app, shop, params) do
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
      read(response, shop, asked_at)
    end
  end

  defp check_secret(%{client_secret: nil}, shop),
    do: Client.failed(%{shop: shop}, :not_configured)

  defp check_secret(_settings, _shop), do: :ok

  defp read(%{status: 200, body: body}, shop, asked_at) do
    with {:ok, body} <- Client.decode(%{shop: shop}, body),
         {:error, _error} <- Keys.from_response(body, asked_at) do
      Client.failed(%{shop: shop}, :bad_response, [], "the token endpoint sent no pair of keys")
    end
  end

  defp read(%{status: status, body: body}, _shop, _asked_at) do
    case JSON.decode(body) do
      {:ok, body} -> {:refused, status, body}
      _ -> {:refused, status, nil}
    end
  end
end
