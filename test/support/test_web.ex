defmodule AshStoreroom.TestWeb do
  @moduledoc false
  # A small Phoenix app with embedded pages.

  defmodule Layouts do
    @moduledoc false
    use Phoenix.Component

    def root(assigns) do
      ~H"""
      <!DOCTYPE html>
      <html>
        <head>
          <title>{assigns[:page_title]}</title>
          <AshStoreroom.Components.app_bridge app={AshStoreroom.TestApp} />
        </head>
        <body>{@inner_content}</body>
      </html>
      """
    end

    def render("closed.html", assigns), do: ~H"<p>Closed. {@try_again?}</p>"

    def render(template, _assigns),
      do: Phoenix.Controller.status_message_from_template(template)
  end

  defmodule HomeLive do
    @moduledoc false
    use Phoenix.LiveView

    alias AshStoreroom.TestShops.Product

    @impl true
    def mount(_params, _session, socket),
      do: {:ok, assign(socket, clicks: 0, titles: [], answer: nil)}

    @impl true
    def handle_params(_params, _uri, socket), do: {:noreply, socket}

    @impl true
    def handle_event("click", _params, socket),
      do: {:noreply, update(socket, :clicks, &(&1 + 1))}

    def handle_event("list", _params, socket) do
      products = Ash.read!(Product, scope: socket.assigns.current_actor)
      {:noreply, assign(socket, titles: Enum.map(products, & &1.title))}
    end

    def handle_event("load", _params, socket) do
      test = Application.fetch_env!(:ash_storeroom, :test_pid)

      {:noreply,
       start_async(socket, :load, fn ->
         send(test, {:loading, self()})
         receive do: (:go -> :loaded)
       end)}
    end

    def handle_event("ask", params, socket) do
      %{current_store: store, current_actor: actor} = socket.assigns
      staff = {actor, params["id_token"]}

      answer =
        case AshStoreroom.query(store, "query { shop { name } }", as_staff: staff) do
          {:ok, %{"shop" => %{"name" => name}}} -> name
          {:error, error} -> error.reason
        end

      {:noreply, assign(socket, answer: answer)}
    end

    def handle_event("save", _params, socket),
      do: {:noreply, AshStoreroom.Live.form_saved(socket, "settings")}

    @impl true
    def handle_info(:tell, socket), do: {:noreply, assign(socket, clicks: 7)}

    @impl true
    def handle_async(:load, {:ok, :loaded}, socket), do: {:noreply, assign(socket, clicks: 100)}

    @impl true
    def render(assigns) do
      ~H"""
      <AshStoreroom.Components.save_bar />
      <p>{@current_store.shop_domain}, staff {@current_actor.staff_id}</p>
      <p>Clicks: {@clicks}</p>
      <p>Needs a visit: {@current_store.needs_reopen_at != nil}</p>
      <.live_component
        module={AshStoreroom.TestWeb.Counter}
        id="counter"
        current_actor={@current_actor}
      />
      <p>Titles: {Enum.join(@titles, ", ")}</p>
      <p>Answer: {@answer}</p>
      """
    end
  end

  defmodule Counter do
    @moduledoc false
    use Phoenix.LiveComponent

    @impl true
    def mount(socket), do: {:ok, assign(socket, count: 0)}

    @impl true
    def handle_event("count", _params, socket) do
      case AshStoreroom.Live.check(socket) do
        {:cont, socket} -> {:noreply, update(socket, :count, &(&1 + 1))}
        {:halt, socket} -> {:noreply, socket}
      end
    end

    @impl true
    def render(assigns) do
      ~H"""
      <button id="counter" phx-click="count" phx-target={@myself}>Counted {@count}</button>
      """
    end
  end

  defmodule CrashLive do
    @moduledoc false
    use Phoenix.LiveView

    @impl true
    def mount(_params, _session, socket) do
      if connected?(socket), do: raise("the page broke"), else: {:ok, socket}
    end

    @impl true
    def render(assigns), do: ~H"<p>Before</p>"
  end

  defmodule Router do
    @moduledoc false
    use Phoenix.Router
    import Phoenix.LiveView.Router

    pipeline :embedded do
      plug(:accepts, ["html"])
      plug(:put_root_layout, html: {AshStoreroom.TestWeb.Layouts, :root})
      plug(:put_header)
      plug(AshStoreroom.Plug, app: AshStoreroom.TestApp)
      plug(:late_header)
    end

    pipeline :own_choices do
      plug :accepts, ["html"]

      plug AshStoreroom.Plug,
        app: AshStoreroom.OtherTestApp,
        input: {__MODULE__, :input, ["Shop of "]},
        refused: {AshStoreroom.TestWeb.Layouts, :closed}
    end

    def input(conn, before), do: %{workspace_name: before <> conn.query_params["who"]}

    pipeline :no_plug do
      plug(:accepts, ["html"])
    end

    scope "/" do
      pipe_through :embedded

      live_session :embedded,
        on_mount: {AshStoreroom.Live, AshStoreroom.TestApp},
        session: {AshStoreroom.Live, :session, []} do
        live("/", AshStoreroom.TestWeb.HomeLive)
        live("/products", AshStoreroom.TestWeb.HomeLive)
        live("/crash", AshStoreroom.TestWeb.CrashLive)
      end
    end

    scope "/own" do
      pipe_through :own_choices

      live_session :own_choices,
        on_mount: {AshStoreroom.Live, AshStoreroom.OtherTestApp},
        session: {AshStoreroom.Live, :session, []} do
        live "/", AshStoreroom.TestWeb.HomeLive
      end
    end

    scope "/wrong" do
      live_session :no_session, on_mount: {AshStoreroom.Live, AshStoreroom.TestApp} do
        live("/session", AshStoreroom.TestWeb.HomeLive)
      end

      live_session :no_plug,
        on_mount: {AshStoreroom.Live, AshStoreroom.TestApp},
        session: {AshStoreroom.Live, :session, []} do
        live("/plug", AshStoreroom.TestWeb.HomeLive)
      end
    end

    # What an app's own plugs may set, before the library's plug and after.
    defp put_header(conn, _opts) do
      conn
      |> put_resp_header("x-frame-options", "SAMEORIGIN")
      |> put_resp_header("content-security-policy", "base-uri 'self'; Frame-Ancestors 'self' *;")
    end

    defp late_header(conn, _opts) do
      if conn.query_params["late"],
        do: put_resp_header(conn, "content-security-policy", "img-src *; frame-ancestors *"),
        else: conn
    end
  end

  defmodule Endpoint do
    @moduledoc false
    use Phoenix.Endpoint, otp_app: :ash_storeroom

    socket("/live", Phoenix.LiveView.Socket)

    plug(Plug.Parsers, parsers: [:urlencoded], pass: ["*/*"])
    plug(AshStoreroom.TestWeb.Router)
  end
end
