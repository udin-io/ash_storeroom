defmodule AshStoreroom.Keys do
  @moduledoc """
  The pair of keys Shopify gives an app for one store: an access token that
  lasts an hour, and a refresh token that lasts 90 days and fetches the next
  pair. `inspect/1` shows neither.
  """

  alias AshStoreroom.Error

  @derive {Inspect, only: [:access_token_expires_at, :refresh_token_expires_at]}
  @enforce_keys [
    :access_token,
    :access_token_expires_at,
    :refresh_token,
    :refresh_token_expires_at
  ]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          access_token: String.t(),
          access_token_expires_at: DateTime.t(),
          refresh_token: String.t(),
          refresh_token_expires_at: DateTime.t()
        }

  @doc """
  Reads the answer of Shopify's token endpoint. `asked_at` is the time before
  the request, so the library never counts a key as valid for too long.

  An answer without both keys and both lifetimes is an error. Shopify sends
  such an answer when the request did not ask for an expiring key.
  """
  @spec from_response(term(), DateTime.t()) :: {:ok, t()} | {:error, Error.t()}
  def from_response(
        %{
          "access_token" => access_token,
          "expires_in" => expires_in,
          "refresh_token" => refresh_token,
          "refresh_token_expires_in" => refresh_expires_in
        },
        asked_at
      )
      when is_binary(access_token) and access_token != "" and is_binary(refresh_token) and
             refresh_token != "" and is_integer(expires_in) and expires_in > 0 and
             is_integer(refresh_expires_in) and refresh_expires_in > 0 do
    {:ok,
     %__MODULE__{
       access_token: access_token,
       access_token_expires_at: DateTime.add(asked_at, expires_in, :second),
       refresh_token: refresh_token,
       refresh_token_expires_at: DateTime.add(asked_at, refresh_expires_in, :second)
     }}
  end

  def from_response(_body, _asked_at), do: {:error, %Error{reason: :bad_response}}
end
