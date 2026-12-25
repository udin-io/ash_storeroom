defmodule AshStoreroom.LiveTest do
  use AshStoreroom.StoreCase

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AshStoreroom.TestShops.Product

  @endpoint AshStoreroom.TestWeb.Endpoint
  @other "hats.myshopify.com"
  @admin "https://admin.shopify.com"

  defp id_token(shop \\ @shop, claims \\ %{}),
    do: AshStoreroom.Test.id_token(TestApp, shop, claims)

  defp open(params, path \\ "/"), do: get(build_conn(), path, params)

  # The page as the browser has it, before its connection.
  defp page(shop \\ @shop, claims \\ %{}, params \\ %{}) do
    conn = open(Map.put(params, "id_token", id_token(shop, claims)))
    assert conn.status == 200
    conn
  end

  defp go_live(conn, token), do: conn |> put_connect_params(%{"id_token" => token}) |> live()

  defp frame(conn) do
    [policy] = Plug.Conn.get_resp_header(conn, "content-security-policy")
    policy
  end

  defp uninstall!, do: {:ok, _} = AshStoreroom.uninstall(TestApp, @shop)

  describe "opening a page" do
    test "a valid token opens the page of the store it names" do
      shopify("one")
      html = page() |> html_response(200)

      assert html =~ "#{@shop}, staff 1"
      assert html =~ ~s(<meta name="shopify-api-key" content="test-client-id")
      assert row().access_token == "shpat_access_of_one"
    end

    test "no token, an old one and another app's open no page" do
      shopify("one")

      for params <- [
            %{},
            %{"id_token" => ""},
            %{"id_token" => %{"a" => "b"}},
            %{"id_token" => id_token(@shop, %{"exp" => 1})},
            %{"id_token" => AshStoreroom.Test.id_token(OtherTestApp, @shop)},
            # The address is no proof.
            %{"shop" => @shop}
          ] do
        conn = open(params)
        html = html_response(conn, 401)
        assert html =~ "Open this app from your Shopify admin"
        assert html =~ "data-ash-storeroom-needs-token"
        assert Plug.Conn.get_resp_header(conn, "cache-control") == ["no-store"]
        refute html =~ "Clicks"
        refute conn.assigns[:current_store]
      end

      refute_received {:token_request, _, _}
      assert [] = Ash.read!(Store, authorize?: false)
    end

    test "when Shopify does not answer, the page says 503 and logs no token" do
      shopify(fn conn, _ -> Req.Test.transport_error(conn, :closed) end)
      token = id_token()
      {conn, log} = with_all_logs(fn -> open(%{"id_token" => token}) end)

      html = html_response(conn, 503)
      assert html =~ "data-ash-storeroom-needs-token"
      assert html =~ "load it again"
      refute html =~ "Open this app"
      refute log =~ token
    end

    test "with the app's own install input and refused page" do
      shopify("one", &shop_answer/1, OtherTestApp)
      assert open(%{}, "/own") |> html_response(401) == "<p>Closed. false</p>"

      token = AshStoreroom.Test.id_token(OtherTestApp, @shop)
      conn = open(%{"id_token" => token, "who" => "Jane"}, "/own")
      assert html_response(conn, 200) =~ @shop
      assert "Shop of Jane by 1" in notes()
    end

    test "a page that crashes while it connects keeps the token out of the log" do
      shopify("one")
      token = id_token()
      # The browser also sends the page's address, which holds the first token.
      first = id_token()
      conn = open(%{"id_token" => first}, "/crash")

      {_, log} =
        with_all_logs(fn ->
          Process.flag(:trap_exit, true)
          catch_exit(go_live(conn, token))
          Process.sleep(50)
        end)

      assert log =~ "the page broke"
      assert log =~ ~s("id_token" => "[FILTERED]")
      refute log =~ token
      refute log =~ first
    end

    test "the app must keep the token out of its log" do
      before = Application.get_env(:phoenix, :filter_parameters)
      on_exit(fn -> Application.put_env(:phoenix, :filter_parameters, before) end)
      shopify("one")

      for {filter, ok?} <- [
            {["password"], false},
            {{:keep, ["id", "id_token"]}, false},
            {["password", "id_token"], true},
            {["token"], true},
            {{:keep, ["id"]}, true}
          ] do
        Application.put_env(:phoenix, :filter_parameters, filter)

        if ok?,
          do: assert(page()),
          else: assert_raise(ArgumentError, ~r/filter_parameters/, fn -> open(%{}) end)
      end
    end
  end

  describe "who may frame a page" do
    test "the signed-in store and Shopify's admin, whatever the app's own header says" do
      shopify("one")

      # The address names another store. The token decides.
      conn = page(@shop, %{}, %{"shop" => @other})
      assert frame(conn) == "base-uri 'self'; frame-ancestors https://#{@shop} #{@admin};"
      assert Plug.Conn.get_resp_header(conn, "x-frame-options") == []

      late = page(@shop, %{}, %{"late" => "1"})
      assert frame(late) == "img-src *; frame-ancestors https://#{@shop} #{@admin};"
    end

    test "before the sign-in, the store in the address, when it is one" do
      assert frame(open(%{"shop" => @shop})) ==
               "base-uri 'self'; frame-ancestors https://#{@shop} #{@admin};"

      for shop <- [
            nil,
            "evil.com",
            "#{@shop}; script-src *",
            "#{@shop} https://evil.com",
            "#{@shop}\n",
            "*.myshopify.com",
            %{"a" => "b"}
          ] do
        assert frame(open(%{"shop" => shop})) == "base-uri 'self'; frame-ancestors #{@admin};"
      end
    end
  end

  describe "the live connection" do
    test "goes on with a token for the same store and person" do
      shopify("one")
      assert {:ok, view, _html} = go_live(page(), id_token())
      assert render_click(view, "click") =~ "Clicks: 1"
      # Each event sees the store as it is now.
      set(row(), needs_reopen_at: DateTime.utc_now())
      assert render_click(view, "click") =~ "Needs a visit: true"
    end

    test "is refused with another store's token, another person's, an old one or none" do
      shopify("one")
      install!("two", shop: @other)
      shopify("one")

      for token <- [
            id_token(@other),
            id_token(@shop, %{"sub" => "2"}),
            id_token(@shop, %{"exp" => 1}),
            nil,
            %{"a" => "b"}
          ] do
        conn = page(@shop, %{}, %{"host" => "abc"})
        # Back to the page it came from, without the old token.
        assert {:error, {:redirect, %{to: "/?host=abc"}}} = go_live(conn, token)
      end
    end

    test "stops once the store removes the app" do
      shopify("one")
      {:ok, view, _html} = go_live(page(), id_token())
      uninstall!()

      assert {:error, {:redirect, %{to: "/"}}} = render_click(view, "click")
    end

    test "stops at the next change of address too" do
      shopify("one")
      {:ok, view, _html} = go_live(page(), id_token())
      assert render_patch(view, "/products") =~ "Clicks: 0"

      uninstall!()
      assert {:error, {:redirect, %{to: "/"}}} = render_patch(view, "/")
    end

    test "stops on its own at the next check" do
      shopify("one")
      {:ok, view, _html} = go_live(page(), id_token())
      uninstall!()
      assert_redirect(view, "/", 2_000)
    end

    test "runs no message to the page after the store removed the app" do
      shopify("one")
      {:ok, view, _html} = go_live(page(), id_token())
      send(view.pid, :tell)
      assert render(view) =~ "Clicks: 7"

      uninstall!()
      send(view.pid, :tell)
      assert_redirect(view, "/")
    end

    test "a LiveComponent that checks stops too, and closes the page it is on" do
      shopify("one")
      {:ok, view, _html} = page(@shop, %{}, %{"host" => "abc"}) |> go_live(id_token())
      assert view |> element("#counter") |> render_click() =~ "Counted 1"

      uninstall!()
      view |> element("#counter") |> render_click()
      assert_redirect(view, "/?host=abc")
    end

    test "when the database does not answer it refuses events and loses no message" do
      shopify("one")
      {:ok, view, _html} = go_live(page(), id_token())
      TestRepo.query!("ALTER TABLE stores RENAME TO stores_away")

      {_, log} = with_all_logs(fn -> render_click(view, "click") end)
      assert log =~ "Could not read #{@shop}"
      assert render(view) =~ "Clicks: 0"
      send(view.pid, :tell)
      assert render(view) =~ "Clicks: 7"
      Process.sleep(300)

      TestRepo.query!("ALTER TABLE stores_away RENAME TO stores")
      assert render_click(view, "click") =~ "Clicks: 8"
    end

    test "drops what a task brings after the store removed the app" do
      Application.put_env(:ash_storeroom, :test_pid, self())
      shopify("one")
      {:ok, view, _html} = go_live(page(), id_token())

      render_click(view, "load")
      assert_receive {:loading, task}
      send(task, :go)
      assert render_async(view) =~ "Clicks: 100"

      render_click(view, "load")
      assert_receive {:loading, task}
      uninstall!()
      send(task, :go)
      assert_redirect(view, "/")
    end

    test "does not open a page for a store that left before it connected" do
      shopify("one")
      conn = page()
      uninstall!()
      assert {:error, {:redirect, %{to: "/"}}} = go_live(conn, id_token())
    end
  end

  test "a page reads its own store's rows and no other's" do
    shoes = install!("one")
    hats = install!("two", shop: @other)

    for {store, title} <- [{shoes, "Boots"}, {hats, "Cap"}] do
      Ash.create!(Product, %{shopify_id: 1, title: title}, authorize?: false, tenant: store.id)
    end

    {:ok, view, _html} = go_live(page(), id_token())
    html = render_click(view, "list")
    assert html =~ "Titles: Boots"
    refute html =~ "Cap"
  end

  test "a save tells the browser which form it was" do
    shopify("one")
    {:ok, view, html} = go_live(page(), id_token())
    assert html =~ ~s(phx-hook="AshStoreroomSaveBar")
    render_click(view, "save")
    assert_push_event(view, "ash_storeroom:saved", %{form: "settings"})
  end

  test "a page set up wrong says what is missing" do
    assert_raise ArgumentError, ~r/session: {AshStoreroom.Live/, fn ->
      get(build_conn(), "/wrong/session")
    end

    assert_raise ArgumentError, ~r/plug AshStoreroom.Plug/, fn ->
      get(build_conn(), "/wrong/plug")
    end
  end

  test "check/1 says what a LiveComponent without the actor needs" do
    assert_raise ArgumentError, ~r/current_actor/, fn ->
      %Phoenix.LiveView.Socket{}
      |> Phoenix.Component.assign(count: 0)
      |> AshStoreroom.Live.check()
    end
  end

  test "a refused connection never leads to another site" do
    conn = %{build_conn(:get, "/") | request_path: "//evil.com/a"}
    actor = AshStoreroom.Actor.new(TestApp, @shop, nil, "1")
    conn = conn |> Plug.Conn.fetch_query_params() |> Plug.Conn.assign(:current_actor, actor)
    assert %{"ash_storeroom" => %{"path" => "/evil.com/a"}} = AshStoreroom.Live.session(conn)
  end
end
