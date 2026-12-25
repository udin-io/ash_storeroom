defmodule ExampleWeb.Layouts do
  use Phoenix.Component

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <title>Greeting</title>
        <script :if={ExampleWeb.StandIn.on?()} src="/stand-in/app-bridge.js">
        </script>
        <AshStoreroom.Components.app_bridge
          :if={not ExampleWeb.StandIn.on?()}
          app={Example.Storeroom}
        />
        <script
          :if={not ExampleWeb.StandIn.on?()}
          src="https://cdn.shopify.com/shopifycloud/polaris.js"
        >
        </script>
        <script type="importmap">
          {"imports": {
            "phoenix": "/js/phoenix/phoenix.mjs",
            "phoenix_live_view": "/js/live_view/phoenix_live_view.esm.js",
            "ash_storeroom": "/js/storeroom/ash_storeroom.js"
          }}
        </script>
        <script type="module" src="/js/app/app.js">
        </script>
        <link rel="stylesheet" href="/js/app/app.css" />
      </head>
      <body>{@inner_content}</body>
    </html>
    """
  end

  def render(template, _assigns), do: Phoenix.Controller.status_message_from_template(template)

  attr :store, :any, required: true
  slot :inner_block, required: true

  def page(assigns) do
    ~H"""
    <s-app-nav>
      <s-link href="/">Greeting</s-link>
      <s-link href="/hours">Opening hours</s-link>
      <s-link href="/products">Products</s-link>
    </s-app-nav>
    <main>
      <p id="signed-in">Signed in to {@store.shop_domain}</p>
      {render_slot(@inner_block)}
    </main>
    """
  end
end

defmodule ExampleWeb.GreetingLive do
  use Phoenix.LiveView

  import AshStoreroom.Components, only: [save_bar: 1]
  import ExampleWeb.Layouts, only: [page: 1]

  @impl true
  def mount(_params, _session, socket), do: {:ok, assign_form(socket)}

  # The hook has just read the store again, so this is its stored greeting.
  defp assign_form(socket) do
    form =
      socket.assigns.current_store
      |> AshPhoenix.Form.for_update(:save_greeting,
        as: "store",
        scope: socket.assigns.current_actor
      )
      |> to_form()

    assign(socket, :form, form)
  end

  @impl true
  def handle_event("validate", params, socket) do
    form = AshPhoenix.Form.validate(socket.assigns.form, params["store"] || %{})
    {:noreply, assign(socket, :form, form)}
  end

  def handle_event("save", params, socket) do
    case AshPhoenix.Form.submit(socket.assigns.form, params: params["store"] || %{}) do
      {:ok, store} ->
        socket = socket |> assign(:current_store, store) |> assign_form()
        {:noreply, AshStoreroom.Live.form_saved(socket, "greeting")}

      {:error, form} ->
        {:noreply, assign(socket, :form, form)}
    end
  end

  def handle_event("discard", _params, socket), do: {:noreply, assign_form(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <.page store={@current_store}>
      <h1>Greeting</h1>
      <.save_bar on_discard="discard" />
      <.form
        for={@form}
        id="greeting"
        phx-change="validate"
        phx-submit="save"
        phx-hook="AshStoreroomSavedForm"
      >
        <label for={@form[:greeting].id}>What shoppers read first</label>
        <input id={@form[:greeting].id} name={@form[:greeting].name} value={@form[:greeting].value} />
        <p :for={{message, _} <- @form[:greeting].errors} class="error">{message}</p>
      </.form>
      <p id="stored">Stored now: {@current_store.greeting || "nothing yet"}</p>
    </.page>
    """
  end
end

defmodule ExampleWeb.HoursLive do
  # Several kinds of field in one form. The bar has no `on_discard` here, so the
  # test sees what the browser does alone. Give yours one.
  use Phoenix.LiveView

  import AshStoreroom.Components, only: [save_bar: 1]
  import ExampleWeb.Layouts, only: [page: 1]

  @days ~w(Monday Tuesday Wednesday)

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, days: @days, hours: hours(socket.assigns.current_store))}

  @impl true
  def handle_event("change", params, socket),
    do: {:noreply, assign(socket, :hours, values(params))}

  def handle_event("save", params, socket) do
    %{current_store: store, current_actor: actor} = socket.assigns
    store = Ash.update!(store, values(params), action: :save_hours, scope: actor)
    socket = assign(socket, current_store: store, hours: hours(store))
    {:noreply, socket |> AshStoreroom.Live.form_saved("hours")}
  end

  defp hours(store),
    do: %{"open_days" => store.open_days, "delivery" => store.delivery, "note" => store.note}

  # A browser sends nothing for a list with no choice.
  defp values(params), do: Map.merge(%{"open_days" => []}, params["store"] || %{})

  @impl true
  def render(assigns) do
    ~H"""
    <.page store={@current_store}>
      <h1>Opening hours</h1>
      <.save_bar />
      <form id="hours" phx-change="change" phx-submit="save" phx-hook="AshStoreroomSavedForm">
        <label for="days">Open on</label>
        <select id="days" name="store[open_days][]" multiple>
          <option :for={day <- @days} selected={day in @hours["open_days"]}>{day}</option>
        </select>
        <fieldset>
          <legend>Orders go by</legend>
          <label :for={way <- ["post", "pickup"]}>
            <input
              type="radio"
              id={way}
              name="store[delivery]"
              value={way}
              checked={@hours["delivery"] == way}
            /> {way}
          </label>
        </fieldset>
        <label for="note">Note</label>
        <input id="note" name="store[note]" value={@hours["note"]} />
      </form>
      <p id="stored">
        Stored now: {Enum.join(@current_store.open_days, " and ")}, {@current_store.delivery}, {@current_store.note ||
          "no note"}
      </p>
      <p>
        <.link id="to-products" navigate="/products">Products</.link>
        <a id="reload" href="/hours">Load this page again</a>
      </p>
    </.page>
    """
  end
end

defmodule ExampleWeb.ProductsLive do
  use Phoenix.LiveView

  import ExampleWeb.Layouts, only: [page: 1]

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_actor
    read = fn -> Ash.read!(Example.Shops.Product, scope: scope) end
    socket = assign(socket, :products, nil)
    {:ok, if(connected?(socket), do: start_async(socket, :products, read), else: socket)}
  end

  @impl true
  def handle_async(:products, {:ok, products}, socket),
    do: {:noreply, assign(socket, :products, products)}

  def handle_async(:products, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, :products, :failed)}

  @impl true
  def render(assigns) do
    ~H"""
    <.page store={@current_store}>
      <h1>Products</h1>
      <p :if={@products == nil}>Loading…</p>
      <p :if={@products == :failed}>We could not load your products. Open the page again.</p>
      <p :if={@products == []}>No products yet. Change one in Shopify and it appears here.</p>
      <ul :if={is_list(@products) and @products != []}>
        <li :for={product <- @products}>{product.title}</li>
      </ul>
    </.page>
    """
  end
end
