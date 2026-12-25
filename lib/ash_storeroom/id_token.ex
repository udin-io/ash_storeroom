defmodule AshStoreroom.IdToken do
  @moduledoc """
  Checks the ID token (once called a session token) that Shopify's App Bridge
  gives an embedded page, per shopify.dev's "ID tokens" page.

  The token must be a compact JWT signed with HS256 and the app's client
  secret. Its `aud` is the app's client id, `exp` is in the future, `nbf` in the
  past, and `iss` is `dest` followed by `/admin`. Shopify gives no advice on
  clock drift; the library allows 5 seconds.
  """

  alias AshStoreroom.{App, Domain, Error}

  @enforce_keys [:shop, :staff_id, :expires_at]
  defstruct [:shop, :staff_id, :expires_at]

  @type t :: %__MODULE__{shop: String.t(), staff_id: String.t(), expires_at: DateTime.t()}

  @leeway 5
  # A real token is under 1 KB.
  @max_size 8_192

  @doc """
  Returns the store and the staff member the token names, or an error with the
  reason `:invalid_token`, `:expired_token` or `:not_configured`.
  """
  @spec verify(App.t(), term()) :: {:ok, t()} | {:error, Error.t()}
  def verify(app, token) when is_binary(token) and byte_size(token) <= @max_size do
    with [header, claims, signature] <- String.split(token, "."),
         {:ok, true} <- check_signature(app, header <> "." <> claims, signature),
         {:ok, %{"alg" => "HS256"}} <- decode(header),
         {:ok, %{} = claims} <- decode(claims),
         {:ok, shop} <- check_claims(claims, App.settings!(app).client_id),
         :ok <- check_time(claims) do
      {:ok,
       %__MODULE__{
         shop: shop,
         staff_id: claims["sub"],
         expires_at: DateTime.from_unix!(claims["exp"])
       }}
    else
      {:error, %Error{} = error} -> {:error, error}
      _ -> refuse(:invalid_token)
    end
  end

  def verify(_app, _token), do: refuse(:invalid_token)

  @doc false
  # For a page that is signed in already: the token must name the same store and
  # the same staff member.
  def verify_person(app, token, shop, staff_id) do
    case verify(app, token) do
      {:ok, %__MODULE__{shop: ^shop, staff_id: ^staff_id} = verified} -> {:ok, verified}
      {:ok, _another} -> {:error, %Error{reason: :invalid_token, shop: shop}}
      error -> error
    end
  end

  defp check_signature(app, signed, signature) do
    App.verify_with_secrets(app, "an ID token", fn secret ->
      Plug.Crypto.secure_compare(sign(secret, signed), signature)
    end)
  end

  defp decode(part) do
    with {:ok, json} <- Base.url_decode64(part, padding: false), do: JSON.decode(json)
  end

  defp check_claims(
         %{"aud" => client_id, "iss" => iss, "dest" => "https://" <> host, "sub" => sub},
         client_id
       )
       when is_binary(client_id) and is_binary(sub) and sub != "" do
    with {:ok, shop} <- Domain.normalize(host),
         true <- iss == "https://" <> host <> "/admin" do
      {:ok, shop}
    else
      _ -> refuse(:invalid_token)
    end
  end

  defp check_claims(_claims, _client_id), do: refuse(:invalid_token)

  # 32 bits of seconds reach the year 2106; a larger number is not a real time.
  defp check_time(%{"exp" => exp, "nbf" => nbf})
       when is_integer(exp) and is_integer(nbf) and exp in 0..0xFFFFFFFF do
    now = System.system_time(:second)

    cond do
      exp + @leeway <= now -> refuse(:expired_token)
      nbf - @leeway > now -> refuse(:invalid_token)
      true -> :ok
    end
  end

  defp check_time(_claims), do: refuse(:invalid_token)

  defp refuse(reason), do: {:error, %Error{reason: reason}}

  @doc false
  def sign(secret, signed) do
    :hmac |> :crypto.mac(:sha256, secret, signed) |> Base.url_encode64(padding: false)
  end
end
