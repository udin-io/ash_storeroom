defmodule Example.EmbeddedPageTest do
  # Drives the app inside the stand-in admin, in a real browser: the plug, the
  # live connection, the library's JavaScript and the save bar together.
  use PhoenixTest.Playwright.Case, async: false

  alias Ecto.Adapters.SQL.Sandbox
  alias Example.Shops.Store

  @app "iframe >> internal:control=enter-frame >> "
  @live @app <> "[data-phx-main].phx-connected"
  @field @app <> "#greeting input[name='store[greeting]']"

  setup do
    pid = Sandbox.start_owner!(Example.Repo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(pid) end)
  end

  defp open(conn, path \\ "/admin"), do: conn |> visit(path) |> assert_has(@live)

  defp greeting, do: Store |> Ash.read_one!(authorize?: false) |> Map.fetch!(:greeting)

  # Runs a script in the app's frame, where `el` finds an element by its id.
  defp in_app(conn, script, check \\ fn _result -> :ok end) do
    evaluate(
      conn,
      """
      (() => {
        const app = document.querySelector("iframe").contentWindow
        const el = id => app.document.getElementById(id)
        const change = field => ["input", "change"].forEach(name =>
          field.dispatchEvent(new app.Event(name, {bubbles: true})))
        #{script}
      })()
      """,
      check
    )
  end

  @chosen """
  return [...el("days").selectedOptions].map(day => day.value)
    .concat(["post", "pickup"].filter(way => el(way).checked), el("note").value).join()
  """
  @change_all """
  el("days").options[1].selected = true; change(el("days"))
  el("pickup").click()
  el("note").value = "Ring"; change(el("note"))
  """

  defp field_holds(conn, value) do
    evaluate(
      conn,
      "document.querySelector('iframe').contentDocument.querySelector('#greeting input[name=\"store[greeting]\"]').value",
      &assert(&1 == value)
    )
  end

  # The bar is in the admin's page, outside the app's frame.
  defp bar_shows(conn), do: assert_has(conn, "body.unsaved #bar")
  defp bar_hidden(conn), do: assert_has(conn, "body:not(.unsaved)")

  test "the page signs its store in and goes live", %{conn: conn} do
    conn
    |> open()
    |> assert_has(@app <> "#signed-in", text: "shoes.myshopify.com")
    |> in_app("return app.location.search", &refute(&1 =~ "id_token"))

    assert %{status: :active} = Ash.read_one!(Store, authorize?: false)
  end

  test "an address without a token gets one and opens", %{conn: conn} do
    conn |> open("/admin?token=none") |> assert_has(@app <> "#signed-in")
  end

  test "outside the admin the page says where to open it", %{conn: conn} do
    conn
    |> visit("/?shop=shoes.myshopify.com")
    |> assert_has("h1", text: "Open this app from your Shopify admin")
  end

  test "the save bar shows after an edit and hides after a save", %{conn: conn} do
    conn = conn |> open() |> bar_hidden() |> screenshot("page.png")

    conn
    |> type(@field, "Welcome")
    |> bar_shows()
    |> screenshot("save_bar.png")
    |> click("#save")
    |> assert_has(@app <> "#stored", text: "Stored now: Welcome")
    |> bar_hidden()

    assert greeting() == "Welcome"
    # The saved value is the field's own now, so the next edit counts from it.
    conn |> type(@field, "!") |> bar_shows() |> click("#discard") |> bar_hidden()
    assert greeting() == "Welcome"
  end

  test "after a save the field holds what the app stored", %{conn: conn} do
    # The app drops the space at the end. Enter saves with the field in use.
    conn
    |> open()
    |> type(@field, "Welcome ")
    |> press(@field, "Enter")
    |> assert_has(@app <> "#stored", text: "Stored now: Welcome")
    |> bar_hidden()
    |> field_holds("Welcome")
  end

  test "a save the app refuses keeps the bar", %{conn: conn} do
    conn
    |> open()
    |> type(@field, String.duplicate("a", 61))
    |> bar_shows()
    |> click("#save")
    |> assert_has(@app <> ".error", text: "Use 60 characters or fewer")
    |> bar_shows()
    |> screenshot("refused.png")
    |> click("#discard")
    |> bar_hidden()
    |> refute_has(@app <> ".error")
    |> field_holds("")

    assert greeting() == nil
  end

  test "a save of one field keeps the choices of the others", %{conn: conn} do
    # Twice, because a first save that empties a field loses it in the second.
    conn = conn |> open("/admin?path=/hours") |> in_app(@change_all) |> bar_shows()

    conn =
      in_app(conn, """
      app.button = app.document.createElement("button")
      Object.assign(app.button, {type: "button", name: "act", value: "publish"})
      el("hours").append(app.button)
      """)

    conn = conn |> click("#save") |> assert_has(@app <> "#stored", text: "Tuesday, pickup, Ring")
    conn = conn |> bar_hidden() |> in_app(@chosen, &assert(&1 == "Tuesday,pickup,Ring"))
    conn = in_app(conn, "return app.button.value", &assert(&1 == "publish"))

    conn
    |> in_app(~s|el("note").value = "Knock"; change(el("note"))|)
    |> bar_shows()
    |> click("#save")
    |> assert_has(@app <> "#stored", text: "Tuesday, pickup, Knock")
    |> bar_hidden()
  end

  test "a field of Shopify's own components tells the server about each change", %{conn: conn} do
    # Like Polaris, it takes part in the form and has no `form` property.
    conn
    |> open("/admin?path=/hours")
    |> in_app("""
    app.customElements.define("s-text-field", class extends app.HTMLElement {
      static formAssociated = true
      #inside = this.attachInternals()
      get name() { return this.getAttribute("name") }
      set value(value) { this.#inside.setFormValue(value) }
    })
    const field = app.document.createElement("s-text-field")
    field.setAttribute("name", "store[note]")
    el("note").removeAttribute("name")
    field.setAttribute("form", "hours")
    el("stored").after(field)
    field.value = "Ring"; change(field)
    """)
    |> assert_has(@app <> "#note[value=Ring]")
  end

  test "a choice of Shopify's own list knows its value when it joins an open page", %{conn: conn} do
    # Like Polaris, a choice in an open page misses the value it came with, and
    # hears each later one.
    conn
    |> open("/admin?path=/hours")
    |> in_app("""
    app.customElements.define("s-choice", class extends app.HTMLElement {
      static observedAttributes = ["value"]
      attributeChangedCallback(_name, _old, value) {
        if (this.isConnected) this.textContent = `knows ${value}`
      }
    })
    const list = app.document.createElement("div")
    list.innerHTML = `<s-choice id="own" value="ar"></s-choice>`
    el("stored").after(list)
    """)
    |> assert_has(@app <> "#own[value=ar]", text: "knows ar")
  end

  test "discard puts every kind of field back, with no help from the server", %{conn: conn} do
    conn
    |> open("/admin?path=/hours")
    |> in_app(@change_all)
    |> bar_shows()
    # The server has drawn the unsaved choices by now.
    |> assert_has(@app <> "#pickup[checked]")
    |> click("#discard")
    |> bar_hidden()
    |> in_app(@chosen, &assert(&1 == "post,"))
  end

  test "the first choice again leaves nothing to save", %{conn: conn} do
    conn
    |> open("/admin?path=/hours")
    |> in_app(~s|el("pickup").click()|)
    |> bar_shows()
    |> assert_has(@app <> "#pickup[checked]")
    |> in_app(~s|el("post").click()|)
    |> bar_hidden()
  end

  test "what someone types while a save is on its way stays, and is unsaved", %{conn: conn} do
    conn
    |> open()
    |> type(@field, "One")
    |> bar_shows()
    # The second value comes before the server can answer the first.
    |> in_app("""
    const field = app.document.querySelector("#greeting input")
    field.form.requestSubmit()
    field.value = "Two"; change(field)
    """)
    |> assert_has(@app <> "#stored", text: "Stored now: One")
    |> field_holds("Two")
    |> bar_shows()
    |> click("#save")
    |> assert_has(@app <> "#stored", text: "Stored now: Two")
    |> bar_hidden()
  end

  test "a link asks about unsaved changes, and only then", %{conn: conn} do
    conn
    |> open("/admin?path=/hours")
    |> in_app(~s|el("note").value = "Ring"; change(el("note"))|)
    |> bar_shows()
    |> in_app(~s|el("to-products").click()|)
    |> assert_has(@app <> "h1", text: "Products")
    |> in_app("return app.asked", &assert(&1 == 1))
    |> bar_hidden()
    |> click("nav button", "Opening hours")
    |> assert_has(@app <> "#to-products")
    |> in_app(~s|el("to-products").click()|)
    |> assert_has(@app <> "p", text: "No products yet")
    |> in_app("return app.asked", &assert(&1 == 1))
  end

  test "a plain link works again and again", %{conn: conn} do
    Enum.reduce(1..5, open(conn, "/admin?path=/hours"), fn _time, conn ->
      conn
      |> in_app(~s|app.document.body.id = "old"; el("reload").click()|)
      |> assert_has(@app <> "body:not(#old) [data-phx-main].phx-connected")
    end)
  end

  test "a token the server keeps refusing stops after three loads", %{conn: conn} do
    test = self()
    token = AshStoreroom.Test.id_token(Example.Storeroom, "shoes.myshopify.com", %{"exp" => 1})

    :telemetry.attach(
      test,
      [:phoenix, :endpoint, :stop],
      fn _name, _time, %{conn: conn}, _config ->
        if conn.path_info == [], do: send(test, {:page, conn.status})
      end,
      nil
    )

    on_exit(fn -> :telemetry.detach(test) end)
    Application.put_env(:example, :stand_in_token, token)
    on_exit(fn -> Application.delete_env(:example, :stand_in_token) end)

    conn |> visit("/admin") |> assert_has(@app <> "h1", text: "Open this app")
    for _ <- 1..4, do: assert_receive({:page, 401}, 2_000)
    refute_receive {:page, _}, 1_000
  end

  test "the page goes live when App Bridge does not answer", %{conn: conn} do
    conn |> visit("/admin?slow=1") |> assert_has(@live, timeout: 5_000)
  end

  test "the admin's menu changes the page in place, over the same connection", %{conn: conn} do
    conn
    |> open()
    |> evaluate("document.querySelector('iframe').contentWindow.sameDocument = true")
    |> click("nav button", "Products")
    |> assert_has(@app <> "h1", text: "Products")
    |> assert_has(@app <> "p", text: "No products yet")
    |> evaluate("document.querySelector('iframe').contentWindow.sameDocument", fn same ->
      assert same == true
    end)
    |> evaluate("document.querySelector('iframe').contentWindow.location.search", fn search ->
      refute search =~ "id_token"
    end)
  end

  @orders "/admin?path=/orders"

  test "a button acts as the staff member, who may be refused", %{conn: conn} do
    conn = conn |> open(@orders) |> in_app("app.before = app.tokens")

    conn
    |> in_app(~s|el("cancel").click(); el("cancel").click()|)
    |> assert_has(@app <> "#answer", text: "You may not do this in this store.")
    # A fresh token for the press, and one press of the two.
    |> in_app("return app.tokens - app.before", &assert(&1 == 1))
    |> in_app("return app.document.body.outerHTML", &refute(&1 =~ "id_token"))
  end

  test "a form acts as the staff member, who may be allowed", %{conn: conn} do
    conn
    |> open(@orders)
    |> type(@app <> "#text", "Leave at the door")
    |> click(@app <> "#save-note")
    |> assert_has(@app <> "#answer", text: "Note saved: Leave at the door")
    |> in_app("return app.document.body.outerHTML", &refute(&1 =~ "id_token"))
  end

  test "a press is dropped when the page changes what it means", %{conn: conn} do
    # Holds the token back, changes the page as the server could, then lets it go.
    # The window hears only the presses that LiveView hears.
    press = """
    const sent = []
    for (const type of ["click", "submit"]) app.addEventListener(type, ({target}) => {
      if (target.hasAttribute(`phx-${type}`)) sent.push(target.id)
    })
    const press = async (act, change) => {
      let answer
      const real = app.shopify.idToken
      app.shopify.idToken = () => new Promise(resolve => answer = resolve)
      act()
      change()
      answer("a-token")
      app.shopify.idToken = real
      await new Promise(resolve => app.setTimeout(resolve, 50))
    }
    const cancel = () => el("cancel").click()
    const save = () => el("note").requestSubmit()
    const order = el("note").elements.order_id
    const button = el("save-note")
    button.name = "act"
    const send = () => button.click()
    return (async () => {
      await press(cancel, () => el("cancel").setAttribute("phx-value-id", "1002"))
      await press(cancel, () => el("cancel").value = "1002")
      await press(save, () => order.value = "1002")
      await press(send, () => button.value = "1002")
      const dropped = sent.length
      await press(cancel, () => {})
      await press(save, () => el("text").value = "typed meanwhile")
      return [dropped, ...sent].join()
    })()
    """

    conn |> open(@orders) |> in_app(press, &assert(&1 == "0,cancel,note"))
  end

  test "a token of another person does nothing", %{conn: conn} do
    conn = open(conn, @orders)
    token = AshStoreroom.Test.id_token(Example.Storeroom, "shoes.myshopify.com", %{"sub" => "2"})
    Application.put_env(:example, :stand_in_token, token)
    on_exit(fn -> Application.delete_env(:example, :stand_in_token) end)

    conn
    |> click(@app <> "#save-note")
    |> assert_has(@app <> "#answer", text: "Shopify did not answer.")
  end

  test "an open page closes once the store removes the app", %{conn: conn} do
    conn = conn |> open() |> in_app(~s|app.document.body.id = "old"|)
    {:ok, _} = AshStoreroom.uninstall(Example.Storeroom, "shoes.myshopify.com")

    # The next key press closes the page. Opening it again signs the store in.
    conn
    |> type(@field, "Late")
    |> assert_has(@app <> "body:not(#old) [data-phx-main].phx-connected")

    assert greeting() == nil
  end
end
