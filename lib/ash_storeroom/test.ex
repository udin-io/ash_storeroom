defmodule AshStoreroom.Test do
  @moduledoc """
  Makes the ID tokens and webhook signatures Shopify would send, for your
  app's tests. Both are signed with the client secret in the app's settings.

  Set `req_options: [plug: {Req.Test, MyApp.Storeroom}]` in `config/test.exs`,
  and answer the library's calls to Shopify with `Req.Test.stub/2`.
  """

  alias AshStoreroom.{App, Hmac, IdToken}

  @doc """
  An ID token for `shop`, valid for one minute, for the staff member "1".
  `claims` replace the token's own.

      AshStoreroom.Test.id_token(MyApp.Storeroom, "shoes.myshopify.com", %{"sub" => "42"})
  """
  @spec id_token(App.t(), String.t(), map()) :: String.t()
  def id_token(app, shop, claims \\ %{}) do
    settings = App.settings!(app)
    now = System.system_time(:second)

    claims =
      Map.merge(
        %{
          "iss" => "https://#{shop}/admin",
          "dest" => "https://#{shop}",
          "aud" => settings.client_id,
          "sub" => "1",
          "exp" => now + 60,
          "nbf" => now,
          "iat" => now,
          "jti" => url64(:crypto.strong_rand_bytes(16)),
          "sid" => url64(:crypto.strong_rand_bytes(16))
        },
        claims
      )

    signed = encode(%{"alg" => "HS256", "typ" => "JWT"}) <> "." <> encode(claims)
    signed <> "." <> IdToken.sign(settings.client_secret, signed)
  end

  @doc "The `X-Shopify-Hmac-Sha256` header for a webhook with this raw body."
  @spec sign(App.t(), binary()) :: String.t()
  def sign(app, body), do: Hmac.sign(App.settings!(app).client_secret, body)

  defp encode(map), do: map |> JSON.encode!() |> url64()
  defp url64(bytes), do: Base.url_encode64(bytes, padding: false)
end
