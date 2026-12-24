defmodule AshStoreroom.Hmac do
  @moduledoc """
  Checks the signature Shopify puts on each webhook, per shopify.dev's "Verify
  webhook deliveries" page: a Base64 HMAC-SHA256 of the raw body, keyed with
  the app's client secret.
  """

  alias AshStoreroom.{App, Error}

  @doc """
  Checks `signature` (the `X-Shopify-Hmac-Sha256` header) against the raw
  bytes of the body.
  """
  @spec verify(App.t(), binary(), term()) :: :ok | {:error, Error.t()}
  def verify(app, body, signature) when is_binary(body) do
    check = fn secret ->
      is_binary(signature) and Plug.Crypto.secure_compare(sign(secret, body), signature)
    end

    case App.verify_with_secrets(app, "a webhook", check) do
      {:ok, true} -> :ok
      {:ok, false} -> {:error, %Error{reason: :invalid_signature}}
      {:error, error} -> {:error, error}
    end
  end

  @doc false
  def sign(secret, body), do: :hmac |> :crypto.mac(:sha256, secret, body) |> Base.encode64()
end
