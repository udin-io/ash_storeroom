defmodule AshStoreroom.Frame do
  @moduledoc """
  Says who may show your pages in a frame: Shopify's admin and one store, per
  shopify.dev's "Set up iframe protection" page. `AshStoreroom.Plug` calls it
  for you.

  Use it yourself on a page that has no signed-in store, such as an error page
  of your own.
  """

  import Plug.Conn

  alias AshStoreroom.Domain

  @admin "https://admin.shopify.com"

  @doc """
  Sets the `frame-ancestors` part of the `Content-Security-Policy` header to
  the admin and `shop`, and keeps the header's other parts. A `shop` that is
  not a store's address adds nothing.

  It works on the answer just before it goes out, so a plug that sets the
  header later does not undo it.
  """
  @spec put(Plug.Conn.t(), term()) :: Plug.Conn.t()
  def put(conn, shop) do
    sources =
      case Domain.normalize(shop) do
        {:ok, shop} -> "https://#{shop} #{@admin}"
        {:error, _error} -> @admin
      end

    conn = put_private(conn, __MODULE__, sources)

    # The last call wins, and one callback is enough.
    if conn.private[:ash_storeroom_frame?] do
      conn
    else
      conn
      |> put_private(:ash_storeroom_frame?, true)
      |> register_before_send(&write/1)
    end
  end

  defp write(conn) do
    others =
      conn
      |> get_resp_header("content-security-policy")
      |> Enum.flat_map(&String.split(&1, ";"))
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.match?(&1, ~r/\Aframe-ancestors(\s|\z)/i)))

    policy = others ++ ["frame-ancestors #{conn.private[__MODULE__]}"]

    conn
    # Old browsers read this one, and it can only name one origin or none.
    |> delete_resp_header("x-frame-options")
    |> delete_resp_header("content-security-policy")
    |> put_resp_header("content-security-policy", Enum.join(policy, "; ") <> ";")
  end
end
