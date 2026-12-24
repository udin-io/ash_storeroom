defmodule AshStoreroom.Domain do
  @moduledoc """
  Checks a store's address. Every address the library sends a request to passes
  `normalize/1` first.
  """

  alias AshStoreroom.Error

  # `\A` and `\z`, because `$` also matches before a trailing newline.
  @shop ~r/\A[a-z0-9][a-z0-9\-]{0,99}\.myshopify\.com\z/

  @doc """
  Returns the address in lower case when it is a store on `myshopify.com`.

      iex> AshStoreroom.Domain.normalize("Shoes.myshopify.com")
      {:ok, "shoes.myshopify.com"}

      iex> {:error, error} = AshStoreroom.Domain.normalize("shoes.myshopify.com.example.org")
      iex> error.reason
      :invalid_shop
  """
  @spec normalize(term()) :: {:ok, String.t()} | {:error, Error.t()}
  def normalize(shop) when is_binary(shop) and byte_size(shop) <= 120 do
    shop = String.downcase(shop, :ascii)
    if Regex.match?(@shop, shop), do: {:ok, shop}, else: invalid()
  end

  def normalize(_shop), do: invalid()

  # The address itself stays out: a caller may log the error.
  defp invalid, do: {:error, %Error{reason: :invalid_shop}}
end
