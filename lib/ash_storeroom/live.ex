defmodule AshStoreroom.Live do
  @moduledoc """
  Keeps a LiveView inside the Shopify admin signed in to one store.

      scope "/", MyAppWeb do
        pipe_through :embedded

        live_session :embedded,
          on_mount: {AshStoreroom.Live, MyApp.Storeroom},
          session: {AshStoreroom.Live, :session, []} do
          live "/", HomeLive
        end
      end

  The pipeline must hold `AshStoreroom.Plug`. The browser must run the
  library's JavaScript, which sends a new ID token with each connection. A
  frame has no cookies, so nothing here uses one.

  Each LiveView has the assigns `@current_store`, `@current_actor` and
  `@current_tenant`. Pass the actor as the scope of your calls, and it brings
  the tenant:

      Ash.read!(MyApp.Catalog.Product, scope: socket.assigns.current_actor)

  The hook reads the store again before each event, each change of address, each
  message to the page and each finished `start_async`, and once a minute. When
  the store has removed the app, nothing runs and the page closes.

  When the database does not answer, the page stays open. An event does not
  run, so the person must try again. A change of address, a message and a
  finished `start_async` do run, because nobody sends those a second time.

  A LiveComponent's own events and `start_async` results do not pass through
  the hook, and neither do the callbacks of an upload. Call `check/1` first in
  those.
  """

  import Phoenix.Component, only: [assign: 2]
  import Phoenix.LiveView

  alias AshStoreroom.{Actor, Error, IdToken}
  alias AshStoreroom.Store.Info
  alias Plug.Conn.Query

  require Logger

  @key "ash_storeroom"
  # The library's own tests set it lower.
  @interval Application.compile_env(:ash_storeroom, :check_interval, 60_000)

  @doc """
  Hands the store the plug signed in to the LiveView. Set it as the
  `live_session`'s `session`. To add values of your own, call it from your own
  function and merge the maps.
  """
  @spec session(Plug.Conn.t()) :: map()
  def session(%{assigns: %{current_actor: %Actor{} = actor}} = conn) do
    %{@key => %{"shop" => actor.shop_domain, "staff_id" => actor.staff_id, "path" => path(conn)}}
  end

  def session(_conn) do
    raise ArgumentError, "put `plug AshStoreroom.Plug, app: ...` in this page's pipeline"
  end

  # Where a refused connection goes: the page it came from, without its token.
  defp path(conn) do
    query = conn.query_params |> Map.delete("id_token") |> Query.encode()
    path = "/" <> String.trim_leading(conn.request_path, "/")
    if query == "", do: path, else: path <> "?" <> query
  end

  @doc false
  def on_mount(app, _params, %{@key => page}, socket) do
    with :ok <- check_connection(app, page, socket),
         {:ok, store} <- AshStoreroom.fetch_store(app, page["shop"]) do
      {:cont,
       socket
       |> assign(current_actor: Actor.new(app, store.shop_domain, store, page["staff_id"]))
       |> put_store(store)
       |> put_private(:ash_storeroom_path, page["path"])
       |> watch()}
    else
      {:error, error} -> {:halt, close(socket, page["path"], error)}
    end
  end

  def on_mount(_app, _params, _session, _socket) do
    raise ArgumentError, """
    the live_session needs the store. Add to it:

        session: {AshStoreroom.Live, :session, []}
    """
  end

  # The first render comes from a request the plug has checked. The connection
  # after it must prove itself, for the same store and the same person.
  defp check_connection(app, page, socket) do
    if connected?(socket) do
      token = get_connect_params(socket)["id_token"]

      case IdToken.verify(app, token) do
        {:ok, %IdToken{} = verified} -> check_same(verified, page)
        error -> error
      end
    else
      :ok
    end
  end

  defp check_same(verified, page) do
    if verified.shop == page["shop"] and verified.staff_id == page["staff_id"],
      do: :ok,
      else: {:error, %Error{reason: :invalid_token, shop: page["shop"]}}
  end

  defp put_store(socket, store),
    do: assign(socket, current_store: store, current_tenant: Info.tenant(store))

  defp watch(socket) do
    if connected?(socket), do: Process.send_after(self(), :ash_storeroom_check, @interval)

    socket
    |> attach_hook(:ash_storeroom, :handle_event, fn _event, _params, socket -> check(socket) end)
    |> attach_hook(:ash_storeroom, :handle_params, fn _params, _uri, socket -> go_on(socket) end)
    |> attach_hook(:ash_storeroom, :handle_async, fn _name, _result, socket -> go_on(socket) end)
    |> attach_hook(:ash_storeroom, :handle_info, &handle_info/2)
  end

  defp handle_info(:ash_storeroom_check, socket) do
    Process.send_after(self(), :ash_storeroom_check, @interval)
    {_, socket} = check(socket)
    {:halt, socket}
  end

  defp handle_info(_message, socket), do: go_on(socket)

  # A page that lost one of these would wait for it for good.
  defp go_on(socket) do
    case read(socket) do
      {:unknown, socket} -> {:cont, socket}
      {:gone, socket} -> {:halt, socket}
      {:ok, socket} -> {:cont, socket}
    end
  end

  @doc """
  Reads the store again. Returns `{:cont, socket}` with the new
  `@current_store`, or `{:halt, socket}` when your work must not run. The page
  closes when the store has removed the app.

  The hook calls it for a LiveView. In a LiveComponent, pass `current_actor` to
  the component and call it yourself:

      def handle_event("rename", params, socket) do
        case AshStoreroom.Live.check(socket) do
          {:cont, socket} -> rename(params, socket)
          {:halt, socket} -> {:noreply, socket}
        end
      end
  """
  @spec check(Phoenix.LiveView.Socket.t()) ::
          {:cont | :halt, Phoenix.LiveView.Socket.t()}
  def check(socket) do
    case read(socket) do
      {:ok, socket} -> {:cont, socket}
      {_, socket} -> {:halt, socket}
    end
  end

  defp read(%{assigns: %{current_actor: %Actor{} = actor}} = socket) do
    case AshStoreroom.fetch_store(actor.app, actor.shop_domain) do
      {:ok, store} ->
        {:ok, put_store(socket, store)}

      {:error, %Error{reason: :not_installed} = error} ->
        {:gone, leave(socket, error)}

      {:error, error} ->
        Logger.error(
          "Could not read #{actor.shop_domain}: #{AshStoreroom.Failure.describe(error)}"
        )

        {:unknown, socket}
    end
  end

  defp read(_socket) do
    raise ArgumentError, "pass `current_actor={@current_actor}` to the LiveComponent"
  end

  defp leave(%{private: %{ash_storeroom_path: path}} = socket, error),
    do: close(socket, path, error)

  # A component does not know the page's address. Its page does, and closes.
  defp leave(socket, _error) do
    send(self(), :ash_storeroom_check)
    socket
  end

  defp close(socket, path, error) do
    Logger.info("A page was closed: #{Exception.message(error)}")
    redirect(socket, to: path || "/")
  end

  @doc """
  Tells the browser that the form with this id is saved, so Shopify's save bar
  goes. Call it only after the save succeeded. See
  `AshStoreroom.Components.save_bar/1`.
  """
  @spec form_saved(Phoenix.LiveView.Socket.t(), String.t()) :: Phoenix.LiveView.Socket.t()
  def form_saved(socket, id), do: push_event(socket, "ash_storeroom:saved", %{form: id})
end
