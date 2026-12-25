defmodule AshStoreroom.Error do
  @moduledoc """
  Every refusal and failure the library returns, as `{:error, error}`.

  Match on `reason`:

    * `:invalid_shop` - the address is not a `myshopify.com` store
    * `:not_configured` - the app has no usable client secret
    * `:invalid_token`, `:expired_token` - the ID token is refused
    * `:invalid_signature` - the webhook's signature is refused
    * `:unauthorized` - Shopify refused the key (HTTP 401)
    * `:forbidden` - Shopify refused the call (HTTP 403), or the staff member of
      an `:as_staff` call may not make it
    * `:not_installed` - no row for this store, or the store removed the app
    * `:needs_reopen` - Shopify no longer takes the store's refresh token. The
      store gets new keys when someone opens the app
    * `:busy` - another process held the store's lock for too long
    * `:throttled` - the store's cost limit is spent and the wait would be too
      long
    * `:graphql` - Shopify answered with errors; `codes` lists them
    * `:http` - any other HTTP status, in `status`
    * `:bad_response` - the answer does not have the expected shape
    * `:transport` - no answer arrived

  An error never holds the store's key, the client secret or anything Shopify
  wrote in a message, because errors end up in logs.
  """

  defexception [:reason, :shop, :status, codes: []]

  @type t :: %__MODULE__{
          reason: atom(),
          shop: String.t() | nil,
          status: pos_integer() | nil,
          codes: [String.t()]
        }

  @impl true
  def message(%__MODULE__{} = error) do
    detail =
      cond do
        error.codes != [] -> " (#{Enum.join(error.codes, ", ")})"
        error.status -> " (HTTP #{error.status})"
        true -> ""
      end

    text(error.reason) <> detail <> if(error.shop, do: " for #{error.shop}", else: "")
  end

  defp text(:invalid_shop), do: "the address is not a myshopify.com store"
  defp text(:not_configured), do: "the app has no client secret of at least 16 bytes"
  defp text(:invalid_token), do: "the ID token is not valid"
  defp text(:expired_token), do: "the ID token has expired"
  defp text(:invalid_signature), do: "the webhook's signature is not valid"
  defp text(:unauthorized), do: "Shopify refused the key"
  defp text(:forbidden), do: "Shopify refused the call"
  defp text(:not_installed), do: "the store does not have the app"
  defp text(:needs_reopen), do: "the store must open the app to get new keys"
  defp text(:busy), do: "another process is changing the store's keys"
  defp text(:throttled), do: "Shopify throttled the call"
  defp text(:graphql), do: "Shopify answered with errors"
  defp text(:http), do: "Shopify answered with an unexpected status"
  defp text(:bad_response), do: "Shopify's answer has an unexpected shape"
  defp text(:transport), do: "no answer arrived from Shopify"
  defp text(reason), do: "Shopify call failed: #{reason}"
end
