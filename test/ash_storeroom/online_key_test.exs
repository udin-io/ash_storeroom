defmodule AshStoreroom.OnlineKeyTest do
  # A call with the staff member's own key. `Req.Test` plays Shopify, so these
  # show what the library sends and refuses, not what Shopify allows a person.
  use AshStoreroom.StoreCase

  import Phoenix.ConnTest
  import Phoenix.LiveViewTest

  alias AshStoreroom.{Actor, Connection}

  @endpoint AshStoreroom.TestWeb.Endpoint
  @other "hats.myshopify.com"
  @query "query { shop { name } }"
  @mutation "mutation { orderCancel(orderId: 1) { job { id } } }"
  @staff_key "shpat_staff_key_of_1"

  setup do
    store = install!("store")
    %{store: store, actor: Actor.new(TestApp, @shop, store, "1")}
  end

  defp id_token(shop \\ @shop, claims \\ %{}),
    do: AshStoreroom.Test.id_token(TestApp, shop, claims)

  defp ending_in(seconds), do: %{"exp" => System.system_time(:second) + seconds}

  # Shape from shopify.dev, "Access tokens" and "Implement token exchange".
  defp online(changes \\ %{}) do
    Map.merge(
      %{
        "access_token" => @staff_key,
        "scope" => "write_orders",
        "expires_in" => 86_399,
        "associated_user_scope" => "read_orders",
        "associated_user" => %{
          "id" => 1,
          "email" => "jane@example.com",
          "email_verified" => true,
          "account_owner" => false,
          "collaborator" => false
        }
      },
      changes
    )
  end

  # Shopify, with `trade` as the token endpoint's answer to an ID token.
  defp shopify_for_staff(api \\ &shop_answer/1, trade \\ online()) do
    shopify(
      fn conn, _params ->
        if is_function(trade), do: trade.(conn), else: Req.Test.json(conn, trade)
      end,
      api
    )
  end

  defp denied(conn) do
    # Shape from shopify.dev, "Response and error codes".
    Req.Test.json(conn, %{
      "data" => %{"orderCancel" => nil},
      "errors" => [
        %{
          "message" => "Access denied for orderCancel field.",
          "extensions" => %{"code" => "ACCESS_DENIED", "requiredAccess" => "`write_orders`"},
          "path" => ["orderCancel"]
        }
      ]
    })
  end

  defp throttled(conn) do
    Req.Test.json(conn, %{
      "errors" => [%{"message" => "Throttled", "extensions" => %{"code" => "THROTTLED"}}],
      "extensions" => %{
        "cost" => %{
          "requestedQueryCost" => 110,
          "throttleStatus" => %{"currentlyAvailable" => 100, "restoreRate" => 100}
        }
      }
    })
  end

  # Answers each call to the Admin API with the next function.
  defp in_turn(answers) do
    {:ok, agent} = Agent.start_link(fn -> answers end)
    fn conn -> Agent.get_and_update(agent, fn [next | rest] -> {next, rest} end).(conn) end
  end

  defp as(actor, token), do: [as_staff: {actor, token}]

  # Everything a tracker could read: the text, the reports and the stacktraces.
  def log(event, %{config: %{test: test}}), do: send(test, {:log_event, event})

  defp with_events(fun) do
    :ok = :logger.add_handler(:online_key, __MODULE__, %{level: :all, config: %{test: self()}})
    {result, text} = with_all_logs(fun)
    :logger.remove_handler(:online_key)
    {result, text <> all(events())}
  end

  defp events do
    receive do
      {:log_event, event} -> [event | events()]
    after
      0 -> []
    end
  end

  defp all(term), do: inspect(term, limit: :infinity, printable_limit: :infinity, structs: false)

  defp refute_secret(text, token) do
    refute text =~ token
    refute text =~ @staff_key
  end

  describe "query/3 as a staff member" do
    test "trades the ID token for the person's key and calls with it", context do
      shopify_for_staff()
      token = id_token()

      assert {:ok, %{"shop" => %{"name" => "Shoes"}}} =
               AshStoreroom.query(context.store, @query, as(context.actor, token))

      assert_received {:token_request, @shop, params}
      assert params["subject_token"] == token
      assert params["subject_token_type"] == "urn:ietf:params:oauth:token-type:id_token"

      assert params["requested_token_type"] ==
               "urn:shopify:params:oauth:token-type:online-access-token"

      assert params["grant_type"] == "urn:ietf:params:oauth:grant-type:token-exchange"
      assert_received {:api_request, @shop, @staff_key}
      refute_received {:api_request, _, _}
    end

    test "without the option the store's key makes the call", %{store: store} do
      shopify_for_staff()
      assert {:ok, _} = AshStoreroom.query(store, @query)
      assert_received {:api_request, @shop, "shpat_access_of_store"}
      refute_received {:token_request, _, _}
    end

    test "each call trades again", %{store: store, actor: actor} do
      shopify_for_staff()
      token = id_token()
      for _ <- 1..2, do: assert({:ok, _} = AshStoreroom.query(store, @query, as(actor, token)))
      for _ <- 1..2, do: assert_received({:token_request, _, _})
    end

    test "each_page/5 reads with the person's key too", %{store: store, actor: actor} do
      page = %{"nodes" => [%{"id" => 1}], "pageInfo" => %{"hasNextPage" => false}}
      shopify_for_staff(&Req.Test.json(&1, %{"data" => %{"orders" => page}}))

      assert {:ok, [%{"id" => 1}]} =
               AshStoreroom.each_page(
                 store,
                 "query { orders }",
                 ["orders"],
                 &{:ok, &1},
                 as(actor, id_token())
               )

      assert_received {:api_request, @shop, @staff_key}
      refute_received {:api_request, _, _}
    end
  end

  describe "a person Shopify refuses" do
    test "gets :forbidden, and the store's key makes no call", %{store: store, actor: actor} do
      shopify_for_staff(&denied/1)

      assert {:error, %Error{reason: :forbidden, codes: ["ACCESS_DENIED"], shop: @shop}} =
               AshStoreroom.query(store, @mutation, as(actor, id_token()))

      assert_received {:api_request, @shop, @staff_key}
      refute_received {:api_request, _, _}
    end

    test "a key Shopify no longer takes is not replaced", %{store: store, actor: actor} do
      shopify_for_staff(&Plug.Conn.send_resp(&1, 401, ""))

      assert {:error, %Error{reason: :unauthorized}} =
               AshStoreroom.query(store, @query, as(actor, id_token()))

      assert_received {:token_request, _, _}
      assert_received {:api_request, @shop, @staff_key}
      refute_received {:token_request, _, _}
      refute_received {:api_request, _, _}
      assert row().access_token == "shpat_access_of_store"
    end
  end

  describe "the ID token" do
    test "must name the page's own store and person, and be valid now", context do
      shopify_for_staff()

      for {token, reason} <- [
            {id_token(@other), :invalid_token},
            {id_token(@shop, %{"sub" => "2"}), :invalid_token},
            {id_token(@shop, ending_in(-30)), :expired_token},
            {AshStoreroom.Test.id_token(OtherTestApp, @shop), :invalid_token},
            {id_token() <> "x", :invalid_token},
            {"", :invalid_token},
            {nil, :invalid_token},
            {%{"a" => "b"}, :invalid_token}
          ] do
        assert {:error, %Error{reason: ^reason}} =
                 AshStoreroom.query(context.store, @query, as(context.actor, token))
      end

      refute_received {:token_request, _, _}
      refute_received {:api_request, _, _}
    end

    test "counts for no other store's row and no other actor", %{store: store, actor: actor} do
      hats = install!("hats", shop: @other)
      shopify_for_staff()

      for {store, actor} <- [
            {hats, actor},
            {store, %{actor | shop_domain: @other}},
            {store, %{actor | app: OtherTestApp}},
            {store, %{actor | staff_id: "2"}},
            {store, %{actor | staff_id: nil}}
          ] do
        assert {:error, %Error{reason: :invalid_token}} =
                 AshStoreroom.query(store, @query, as(actor, id_token()))
      end

      refute_received {:token_request, _, _}
    end

    test "opens nothing once the store removed the app", %{store: store, actor: actor} do
      {:ok, _} = AshStoreroom.uninstall(TestApp, @shop)
      shopify_for_staff()

      assert {:error, %Error{reason: :not_installed}} =
               AshStoreroom.query(store, @query, as(actor, id_token()))

      refute_received {:token_request, _, _}
    end
  end

  describe "the trade" do
    test "refuses a key of another person or of nobody", %{store: store, actor: actor} do
      for changes <- [
            %{"associated_user" => %{"id" => 2}},
            %{"associated_user" => %{"id" => nil}},
            %{"associated_user" => nil},
            %{"access_token" => ""},
            %{"access_token" => nil},
            %{"expires_in" => nil},
            %{"expires_in" => 0}
          ] do
        shopify_for_staff(&shop_answer/1, online(changes))

        assert {:error, %Error{reason: :bad_response}} =
                 AshStoreroom.query(store, @query, as(actor, id_token())),
               "#{inspect(changes)} was accepted"
      end

      # The store's own keys, which carry every right the app has.
      shopify("store")

      assert {:error, %Error{reason: :bad_response}} =
               AshStoreroom.query(store, @query, as(actor, id_token()))

      refute_received {:api_request, _, _}
    end

    test "that fails makes no call at all", %{store: store, actor: actor} do
      for {answer, reason} <- [
            {&Plug.Conn.send_resp(&1, 400, ~s({"error":"invalid_subject_token"})),
             :invalid_token},
            {&Plug.Conn.send_resp(&1, 401, ""), :http},
            {&Plug.Conn.send_resp(&1, 500, ""), :http},
            {&Plug.Conn.send_resp(&1, 200, "<html>"), :bad_response},
            {&Req.Test.transport_error(&1, :timeout), :transport}
          ] do
        shopify_for_staff(&shop_answer/1, answer)

        assert {:error, %Error{reason: ^reason}} =
                 AshStoreroom.query(store, @query, as(actor, id_token()))
      end

      refute_received {:api_request, _, _}
    end
  end

  describe "a throttled call" do
    test "is tried again with the same key", %{store: store, actor: actor} do
      shopify_for_staff(in_turn([&throttled/1, &shop_answer/1]))
      assert {:ok, _} = AshStoreroom.query(store, @query, as(actor, id_token()))

      assert_received {:token_request, _, _}
      refute_received {:token_request, _, _}
      for _ <- 1..2, do: assert_received({:api_request, @shop, @staff_key})
    end

    test "stops when the ID token ends, before the time limit", %{store: store, actor: actor} do
      shopify_for_staff(&throttled/1)
      started = System.monotonic_time(:millisecond)

      assert {:error, %Error{reason: :throttled}} =
               AshStoreroom.query(store, @query, as(actor, id_token(@shop, ending_in(2))))

      assert System.monotonic_time(:millisecond) - started < 2_000
    end

    test "stops when the key ends", %{store: store, actor: actor} do
      shopify_for_staff(&throttled/1, online(%{"expires_in" => 1}))
      started = System.monotonic_time(:millisecond)

      assert {:error, %Error{reason: :throttled}} =
               AshStoreroom.query(store, @query, as(actor, id_token()))

      assert System.monotonic_time(:millisecond) - started < 1_000
    end

    test "fails at once for a page that cannot wait", %{store: store, actor: actor} do
      shopify_for_staff(&throttled/1)
      opts = [throttle: :fail_fast] ++ as(actor, id_token())
      assert {:error, %Error{reason: :throttled}} = AshStoreroom.query(store, @query, opts)
      assert_received {:api_request, _, _}
      refute_received {:api_request, _, _}
    end
  end

  describe "a call set up wrong" do
    test "says so without the token, and never uses the store's key", context do
      %{store: store, actor: actor} = context
      shopify_for_staff()
      token = id_token()
      connection = Connection.new(TestApp, @shop, "shpat_a_key_of_my_own")

      for {store, opts} <- [
            {store, [as_staff: nil]},
            {store, [as_staff: token]},
            {store, [as_staff: {"1", token}]},
            {store, [as_staff: {nil, token}]},
            {store, [max_wiat: 5, as_staff: {actor, token}]},
            {store, [as_stafff: {actor, token}]},
            {connection, [as_staff: {actor, token}]},
            {store, %{as_staff: {actor, token}}},
            {store, [{:as_staff, actor, token}]},
            {store, [{:as_staff, {actor, token}}, token]}
          ] do
        error = assert_raise ArgumentError, fn -> AshStoreroom.query(store, @query, opts) end
        refute Exception.message(error) =~ token

        error =
          assert_raise ArgumentError, fn ->
            AshStoreroom.each_page(store, @query, ["shop"], &{:ok, &1}, opts)
          end

        refute Exception.message(error) =~ token
      end

      refute_received {:token_request, _, _}
      refute_received {:api_request, _, _}
    end
  end

  describe "the key and the ID token" do
    test "are in no log line and no error, whatever Shopify answers", context do
      %{store: store, actor: actor} = context
      token = id_token()
      echo = @staff_key <> " " <> token
      codes = %{"errors" => [%{"message" => echo, "extensions" => %{"code" => echo}}]}

      for {api, trade} <- [
            {&shop_answer/1, online()},
            {&denied/1, online()},
            {&Req.Test.json(&1, codes), online()},
            {&Plug.Conn.send_resp(&1, 500, echo), online()},
            {&Plug.Conn.send_resp(&1, 401, echo), online()},
            {&Plug.Conn.send_resp(&1, 200, echo), online()},
            {&Req.Test.transport_error(&1, :closed), online()},
            {&shop_answer/1, online(%{"associated_user" => %{"id" => echo}})},
            {&shop_answer/1, &Plug.Conn.send_resp(&1, 400, echo)},
            {&shop_answer/1, &Plug.Conn.send_resp(&1, 200, echo)}
          ] do
        shopify_for_staff(api, trade)
        {answer, log} = with_events(fn -> AshStoreroom.query(store, @query, as(actor, token)) end)
        refute_secret(log, token)
        refute_secret(all(answer), token)
      end
    end

    # What the HTTP client raises can quote the request: a function that gets
    # an argument it does not know lists all of them.
    test "are not in what a crash during the call says", %{store: store, actor: actor} do
      token = id_token()
      refuse = fn conn -> :erlang.raise(:error, :function_clause, quoting(conn, token)) end

      for {api, trade} <- [
            {refuse, online()},
            {&shop_answer/1, refuse},
            {fn _ -> raise "sent #{@staff_key} #{token}" end, online()},
            {fn _ -> throw({@staff_key, token}) end, online()},
            {fn _ -> exit({:noproc, {GenServer, :call, [@staff_key, token]}}) end, online()}
          ] do
        shopify_for_staff(api, trade)

        {message, stacktrace} =
          try do
            AshStoreroom.query(store, @query, as(actor, token))
          rescue
            error -> {Exception.message(error), __STACKTRACE__}
          end

        assert message =~ "staff member's key"
        refute_secret(message <> all(stacktrace), token)
      end
    end

    defp quoting(conn, token),
      do: [{Some.Client, :run, [conn.req_headers, @staff_key, token], [line: 1]}]

    test "are in no row and no job", %{store: store, actor: actor} do
      shopify_for_staff()
      token = id_token()
      before = {row().access_token, row().refresh_token}
      assert {:ok, _} = AshStoreroom.query(store, @query, as(actor, token))

      assert {row().access_token, row().refresh_token} == before

      %{rows: tables} =
        TestRepo.query!("SELECT tablename FROM pg_tables WHERE schemaname = 'public'")

      assert ["stores"] in tables
      assert ["oban_jobs"] in tables

      for [table] <- tables do
        %{rows: rows} = TestRepo.query!(~s(SELECT t::text FROM "#{table}" t))
        refute_secret(all(rows), token)
      end
    end
  end

  describe "in a page" do
    defp open_page do
      {:ok, view, _html} =
        build_conn()
        |> get("/", %{"id_token" => id_token()})
        |> put_connect_params(%{"id_token" => id_token()})
        |> live()

      view
    end

    test "an event's fresh token makes the call as the person signed in" do
      shopify_for_staff()
      view = open_page()

      assert render_click(view, "ask", %{"id_token" => id_token()}) =~ "Answer: Shoes"
      assert_received {:api_request, @shop, @staff_key}

      for claims <- [%{"sub" => "2"}, ending_in(-30)] do
        html = render_click(view, "ask", %{"id_token" => id_token(@shop, claims)})
        assert html =~ ~r/Answer: (invalid|expired)_token/
      end

      assert render_click(view, "ask", %{}) =~ "Answer: invalid_token"
      refute_received {:api_request, _, _}
    end

    test "the call leaves neither in the page's process nor in the log" do
      shopify_for_staff()
      view = open_page()
      token = id_token()

      {html, log} = with_events(fn -> render_click(view, "ask", %{"id_token" => token}) end)
      assert html =~ "Answer: Shoes"
      assert log =~ "HANDLE EVENT"
      refute_secret(log, token)

      refute_secret(all(:sys.get_state(view.pid)), token)

      refute_secret(
        all(Process.info(view.pid, [:dictionary, :messages, :current_stacktrace])),
        token
      )
    end

    test "a page that crashes during the call reports neither" do
      shopify_for_staff(fn conn -> raise "sent #{all(conn.req_headers)}" end)
      view = open_page()
      token = id_token()

      {_, log} =
        with_events(fn ->
          Process.flag(:trap_exit, true)
          monitor = Process.monitor(view.pid)
          catch_exit(render_click(view, "ask", %{"id_token" => token}))
          assert_receive {:DOWN, ^monitor, _, _, _}, 2_000
          Process.sleep(50)
        end)

      assert log =~ "Last message"
      assert log =~ "staff member's key"
      refute_secret(log, token)
    end
  end
end
