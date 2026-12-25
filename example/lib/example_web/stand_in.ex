defmodule ExampleWeb.StandIn do
  @moduledoc """
  A stand-in for the Shopify admin, so you can try the app and test it in a
  browser with no store and no call to Shopify. Open `/admin`.

  Never copy this into a real app. It signs anyone in, and it lets a page of
  your own frame the app.
  """

  @behaviour Plug

  import Plug.Conn

  @shop "shoes.myshopify.com"

  def on?, do: Application.fetch_env!(:example, :stand_in)

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts), do: if(on?(), do: conn |> fetch_query_params() |> route(), else: conn)

  defp route(%{path_info: ["admin"]} = conn) do
    # `?token=none` opens the app the way a stale address would, `?slow=1` with
    # an App Bridge that never answers, and `?path=/hours` on another page.
    params = conn.query_params
    token = if params["token"] == "none", do: %{}, else: %{"id_token" => token()}

    query =
      %{"shop" => @shop, "embedded" => "1"}
      |> Map.merge(token)
      |> Map.merge(Map.take(params, ["slow"]))

    page =
      EEx.eval_file(asset("admin.html.eex"),
        assigns: [src: (params["path"] || "/") <> "?" <> URI.encode_query(query)]
      )

    conn |> put_resp_content_type("text/html") |> send_resp(200, page) |> halt()
  end

  defp route(%{path_info: ["stand-in", "app-bridge.js"]} = conn) do
    conn
    |> put_resp_content_type("text/javascript")
    |> send_file(200, asset("app_bridge_stand_in.js"))
    |> halt()
  end

  defp route(%{path_info: ["stand-in", "token"]} = conn),
    do: conn |> send_resp(200, token()) |> halt()

  # The library lets only Shopify's admin frame a page. This adds the stand-in,
  # which has the app's own address.
  defp route(conn) do
    register_before_send(conn, fn conn ->
      update_resp_header(conn, "content-security-policy", "", fn policy ->
        String.replace(policy, "frame-ancestors ", "frame-ancestors 'self' ")
      end)
    end)
  end

  # A test sets a token of its own.
  defp token do
    Application.get_env(:example, :stand_in_token) ||
      AshStoreroom.Test.id_token(Example.Storeroom, @shop)
  end

  defp asset(name), do: Path.expand("../../assets/#{name}", __DIR__)

  defmodule Shopify do
    @moduledoc false
    # Answers the library's calls to Shopify. Its one person may not cancel an
    # order.
    @behaviour Plug

    @staff_key "stand-in-staff-key"

    @impl Plug
    def init(opts), do: opts

    @impl Plug
    def call(conn, _opts) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      key = conn |> Plug.Conn.get_req_header("x-shopify-access-token") |> List.first()
      Req.Test.json(conn, answer(key, body))
    end

    defp answer(@staff_key, body) do
      if body =~ "orderCancel" do
        denied = %{"message" => "Access denied", "extensions" => %{"code" => "ACCESS_DENIED"}}
        %{"data" => nil, "errors" => [denied]}
      else
        %{"data" => %{"orderUpdate" => %{"order" => %{"note" => "saved"}}}}
      end
    end

    defp answer(nil, body) do
      if body =~ "online-access-token", do: staff_key(), else: store_keys()
    end

    defp staff_key do
      %{
        "access_token" => @staff_key,
        "expires_in" => 86_399,
        "associated_user" => %{"id" => 1}
      }
    end

    defp store_keys do
      %{
        "access_token" => "stand-in-access-token",
        "expires_in" => 3600,
        "refresh_token" => "stand-in-refresh-token",
        "refresh_token_expires_in" => 7_776_000
      }
    end
  end
end
