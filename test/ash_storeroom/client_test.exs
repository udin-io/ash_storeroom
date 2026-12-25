defmodule AshStoreroom.ClientTest do
  # The settings sit in the application environment, so these run one by one.
  use AshStoreroom.Case, async: false

  alias AshStoreroom.{Connection, Error}

  @moduletag :capture_log
  @key "shpat_client_test_key_9d2e"
  @shop "a.myshopify.com"

  defp connection(shop \\ @shop), do: Connection.new(TestApp, shop, @key)

  defp stub(fun), do: Req.Test.stub(TestApp, fun)

  # Answers each request with the next item, and tells the test about it.
  defp answers(items) do
    test = self()
    {:ok, agent} = Agent.start_link(fn -> items end)

    stub(fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:request, conn, JSON.decode!(body)})

      agent |> Agent.get_and_update(fn [next | rest] -> {next, rest} end) |> answer(conn)
    end)
  end

  defp answer(fun, conn) when is_function(fun), do: fun.(conn)
  defp answer(body, conn), do: Req.Test.json(conn, body)

  # Shape from shopify.dev, "GraphQL Admin API rate limits".
  defp throttled(wanted, available, rate) do
    %{
      "errors" => [%{"message" => "Throttled", "extensions" => %{"code" => "THROTTLED"}}],
      "extensions" => %{
        "cost" => %{
          "requestedQueryCost" => wanted,
          "actualQueryCost" => nil,
          "throttleStatus" => %{
            "maximumAvailable" => 2000.0,
            "currentlyAvailable" => available,
            "restoreRate" => rate
          }
        }
      }
    }
  end

  defp shop_answer, do: %{"data" => %{"shop" => %{"name" => "Shoes"}}}

  defmodule FakeAdapter do
    # Tells the test the request's options and answers with what it was given.
    def run(request) do
      send(self(), {:options, request.options})
      {request, Process.get(__MODULE__)}
    end
  end

  describe "query/3" do
    test "asks the store's admin API with its key and returns the data" do
      answers([shop_answer()])

      assert {:ok, %{"shop" => %{"name" => "Shoes"}}} =
               AshStoreroom.query(connection(), "query { shop { name } }", variables: %{first: 1})

      assert_received {:request, conn, body}
      assert conn.host == @shop
      assert conn.scheme == :https
      assert conn.method == "POST"
      assert conn.request_path == "/admin/api/2026-10/graphql.json"
      assert Plug.Conn.get_req_header(conn, "x-shopify-access-token") == [@key]
      assert body == %{"query" => "query { shop { name } }", "variables" => %{"first" => 1}}
    end

    test "an answer with errors is an error that carries only their codes" do
      answers([
        %{
          "data" => %{"shop" => nil},
          "errors" => [
            %{"message" => "owner@example.com", "extensions" => %{"code" => "ACCESS_DENIED"}},
            %{"message" => "no code here"},
            %{"extensions" => %{"code" => "owner@example.com"}}
          ]
        }
      ])

      {answer, log} = with_all_logs(fn -> AshStoreroom.query(connection(), "query { shop }") end)

      assert {:error, %Error{reason: :graphql, codes: codes} = error} = answer
      assert codes == ["ACCESS_DENIED", "UNKNOWN", "UNKNOWN"]
      assert Exception.message(error) =~ "ACCESS_DENIED"
      refute inspect(error) =~ "owner@example.com"
      refute log =~ "owner@example.com"
    end

    test "each refusal by status has its own reason" do
      for {status, reason} <- [{401, :unauthorized}, {403, :forbidden}, {500, :http}] do
        answers([&Plug.Conn.send_resp(&1, status, "nope")])

        assert {:error, %Error{reason: ^reason, status: ^status, shop: @shop}} =
                 AshStoreroom.query(connection(), "query { shop { name } }")
      end
    end

    test "a call that fails is sent once, whatever the app's request options say" do
      change_settings(TestApp, req_options: [plug: {Req.Test, TestApp}, retry: :transient])
      answers([&Plug.Conn.send_resp(&1, 500, ""), shop_answer()])

      assert {:error, %Error{status: 500}} =
               AshStoreroom.query(connection(), "mutation { tagsAdd { id } }")

      assert_received {:request, _, _}
      refute_received {:request, _, _}
    end

    test "a lost connection is an error" do
      stub(&Req.Test.transport_error(&1, :timeout))

      assert {:error, %Error{reason: :transport}} =
               AshStoreroom.query(connection(), "query { shop { name } }")
    end

    test "an app with no settings asks nothing" do
      configure(TestApp, [])

      assert_raise ArgumentError, ~r/config :ash_storeroom, AshStoreroom.TestApp/, fn ->
        AshStoreroom.query(connection(), "query { shop { name } }")
      end
    end
  end

  describe "a throttled answer" do
    test "waits until the points it needs are back, then succeeds" do
      # 30 points short at 100 a second is 300 ms.
      answers([throttled(130, 100, 100), shop_answer()])
      started = System.monotonic_time(:millisecond)

      assert {:ok, %{"shop" => _}} =
               AshStoreroom.query(connection(), "query { shop { name } }")

      waited = System.monotonic_time(:millisecond) - started
      assert waited >= 300
      assert waited < 1_500
    end

    test "never waits past the cap" do
      # 1,900 points short at 100 a second is 19 seconds.
      answers([throttled(2000, 100, 100), shop_answer()])
      started = System.monotonic_time(:millisecond)

      assert {:error, %Error{reason: :throttled}} =
               AshStoreroom.query(connection(), "query { shop { name } }", max_wait: 500)

      assert System.monotonic_time(:millisecond) - started < 500
      assert_received {:request, _, _}
      refute_received {:request, _, _}
    end

    test "the cap covers every wait of one call together" do
      answers(List.duplicate(throttled(120, 100, 100), 20))
      started = System.monotonic_time(:millisecond)

      assert {:error, %Error{reason: :throttled}} =
               AshStoreroom.query(connection(), "query { shop { name } }", max_wait: 700)

      assert System.monotonic_time(:millisecond) - started < 1_000
    end

    test "an answer that asks for no wait still slows the calls down" do
      answers(List.duplicate(throttled(1, 100, 100), 50))

      assert {:error, %Error{reason: :throttled}} =
               AshStoreroom.query(connection(), "query { shop { name } }", max_wait: 1_000)

      # Waits of 100, 200 and 400 ms fit in a second; the next, 800, does not.
      for _ <- 1..4, do: assert_received({:request, _, _})
      refute_received {:request, _, _}
    end

    test "a header that is no plain number of seconds counts as one second" do
      answers([
        fn conn ->
          conn
          |> Plug.Conn.put_resp_header("retry-after", "1e999")
          |> Plug.Conn.send_resp(429, "")
        end,
        shop_answer()
      ])

      assert {:ok, _} = AshStoreroom.query(connection(), "query { shop { name } }")
    end

    test "a 429 waits as long as its header says" do
      answers([
        fn conn ->
          conn
          |> Plug.Conn.put_resp_header("retry-after", "0.3")
          |> Plug.Conn.send_resp(429, "")
        end,
        shop_answer()
      ])

      started = System.monotonic_time(:millisecond)
      assert {:ok, _} = AshStoreroom.query(connection(), "query { shop { name } }")
      assert System.monotonic_time(:millisecond) - started >= 300
    end

    test "fails at once for a caller that cannot wait" do
      answers([throttled(130, 100, 100), shop_answer()])

      assert {:error, %Error{reason: :throttled}} =
               AshStoreroom.query(connection(), "query { shop { name } }", throttle: :fail_fast)

      assert_received {:request, _, _}
      refute_received {:request, _, _}
    end
  end

  describe "the time limits" do
    defp request_options(settings, opts) do
      answer = Req.Response.new(status: 200, body: JSON.encode!(shop_answer()))
      Process.put(FakeAdapter, answer)
      change_settings(TestApp, req_options: [adapter: FakeAdapter] ++ settings)
      assert {:ok, _} = AshStoreroom.query(connection(), "query { shop { name } }", opts)
      assert_received {:options, options}
      options
    end

    test "every request has a limit on the connection, each piece and the whole" do
      options = request_options([], [])
      assert options.finch[:conn_opts] == [transport_opts: [timeout: 5_000]]
      assert options.finch[:pool_timeout] == 5_000
      assert options.receive_timeout == 15_000
      assert options.request_timeout == 30_000
    end

    # A renewal holds the store's lock while it waits.
    test "the limits of a token request add up to less than 10 seconds, whatever the app sets" do
      Process.put(FakeAdapter, Req.Response.new(status: 500, body: ""))

      change_settings(TestApp,
        req_options: [
          adapter: FakeAdapter,
          receive_timeout: 60_000,
          connect_options: [timeout: 60_000]
        ]
      )

      AshStoreroom.TokenExchange.refresh(TestApp, "shoes.myshopify.com", "key")
      assert_received {:options, options}
      connect = options.finch[:conn_opts][:transport_opts][:timeout]
      assert options.finch[:pool_timeout] + connect + options.request_timeout < 10_000
    end

    test "a request never gets longer than the call has left" do
      assert request_options([], max_wait: 800).request_timeout <= 800
    end

    test "an app that sets a proxy keeps the connection limit" do
      options = request_options([connect_options: [hostname: "proxy"]], [])
      assert options.finch[:conn_opts] == [hostname: "proxy", transport_opts: [timeout: 5_000]]
    end

    # No other test here opens a connection, and Req checks some options only
    # when it does. A closed port of this machine stands in for the proxy, so
    # nothing reaches Shopify.
    test "Req takes the options when it opens a connection" do
      proxy = {:http, "127.0.0.1", 1, []}
      start_supervised!({Finch, name: MyFinch, pools: %{default: [conn_opts: [proxy: proxy]]}})

      for options <- [[connect_options: [proxy: proxy]], [finch: [name: MyFinch]]] do
        change_settings(TestApp, req_options: options)

        for call <- [
              fn -> AshStoreroom.query(connection(), "query { shop { name } }") end,
              fn -> AshStoreroom.TokenExchange.refresh(TestApp, "shoes.myshopify.com", "key") end
            ] do
          assert {{:error, %Error{reason: :transport}}, log} = with_all_logs(call)
          assert log =~ "econnrefused"
        end
      end
    end

    test "an option it does not know is refused" do
      for opts <- [[throttle: :never], [max_wait: :infinity], [max_wiat: 5]] do
        assert_raise ArgumentError, fn ->
          AshStoreroom.query(connection(), "query { a }", opts)
        end
      end
    end
  end

  describe "each_page/5" do
    @query "query($cursor: String) { products(first: 2, after: $cursor) { nodes { id } } }"

    defp page(ids, page_info) do
      %{
        "data" => %{
          "products" => %{"nodes" => Enum.map(ids, &%{"id" => &1}), "pageInfo" => page_info}
        }
      }
    end

    defp ids(nodes), do: {:ok, Enum.map(nodes, & &1["id"])}

    test "reads every page and joins what each one returned" do
      answers([
        page([1, 2], %{"hasNextPage" => true, "endCursor" => "c1"}),
        page([3, 4], %{"hasNextPage" => true, "endCursor" => "c2"}),
        page([5], %{"hasNextPage" => false, "endCursor" => "c3"})
      ])

      assert {:ok, [1, 2, 3, 4, 5]} =
               AshStoreroom.each_page(connection(), @query, ["products"], &ids/1,
                 variables: %{size: 2}
               )

      assert_received {:request, _, %{"variables" => %{"cursor" => nil, "size" => 2}}}
      assert_received {:request, _, %{"variables" => %{"cursor" => "c1", "size" => 2}}}
      assert_received {:request, _, %{"variables" => %{"cursor" => "c2"}}}
    end

    test "a page that does not say it is the last is an error, never a part of the list" do
      for page_info <- [%{}, nil, %{"hasNextPage" => true}, %{"hasNextPage" => nil}] do
        answers([
          page([1, 2], %{"hasNextPage" => true, "endCursor" => "c1"}),
          page([3], page_info)
        ])

        assert {:error, %Error{reason: :bad_response}} =
                 AshStoreroom.each_page(connection(), @query, ["products"], &ids/1)
      end
    end

    test "a page that points back at an earlier one is an error" do
      c1 = page([1], %{"hasNextPage" => true, "endCursor" => "c1"})
      c2 = page([2], %{"hasNextPage" => true, "endCursor" => "c2"})
      answers([c1, c2, c1, c2, c1, c2])

      assert {:error, %Error{reason: :bad_response}} =
               AshStoreroom.each_page(connection(), @query, ["products"], &ids/1)
    end

    test "a path that leads to no list is an error" do
      answers([shop_answer()])

      assert {:error, %Error{reason: :bad_response}} =
               AshStoreroom.each_page(connection(), @query, ["products"], &ids/1)
    end

    test "an error from the caller's function stops the walk" do
      answers([page([1], %{"hasNextPage" => true, "endCursor" => "c1"})])

      assert {:error, :disk_full} =
               AshStoreroom.each_page(connection(), @query, ["products"], fn _ ->
                 {:error, :disk_full}
               end)
    end
  end

  describe "the store's address" do
    test "an address outside myshopify.com is refused and nothing is sent" do
      test = self()

      stub(fn conn ->
        send(test, :sent)
        Req.Test.json(conn, shop_answer())
      end)

      for shop <- [
            "evil.com",
            "a.myshopify.com.evil.com",
            "a.myshopify.com\n",
            "a.myshopify.com/x",
            "evil.com#a.myshopify.com",
            "evil.com@a.myshopify.com",
            "-a.myshopify.com",
            ".myshopify.com",
            "a.myshopify.com:8080",
            "",
            nil
          ] do
        assert {:error, %Error{reason: :invalid_shop}} =
                 AshStoreroom.query(connection(shop), "query { shop { name } }"),
               "#{inspect(shop)} was accepted"
      end

      refute_received :sent

      assert {:ok, _} = AshStoreroom.query(connection(), "query { shop { name } }")
      assert_received :sent
    end

    test "a redirect is not followed, so the key goes to no other host" do
      test = self()

      stub(fn conn ->
        send(test, {:host, conn.host})

        conn
        |> Plug.Conn.put_resp_header("location", "https://evil.com/")
        |> Plug.Conn.send_resp(307, "")
      end)

      # The app's own request options cannot turn redirects back on.
      change_settings(TestApp,
        req_options: [plug: {Req.Test, TestApp}, redirect: true, retry: :transient]
      )

      assert {:error, %Error{reason: :http, status: 307}} =
               AshStoreroom.query(connection(), "query { shop { name } }")

      assert_received {:host, @shop}
      refute_received {:host, _}
    end
  end

  describe "the store's key" do
    test "is in no error and no log line, whatever the answer" do
      echo = %{"errors" => [%{"message" => @key, "extensions" => %{"code" => @key}}]}

      cases = [
        {:graphql, &Req.Test.json(&1, echo)},
        {:http, &Plug.Conn.send_resp(&1, 500, @key)},
        {:unauthorized, &Plug.Conn.send_resp(&1, 401, @key)},
        {:throttled, &Req.Test.json(&1, throttled(9_000, 0, 1))},
        {:bad_response, &Req.Test.json(&1, [@key])},
        {:transport, &Req.Test.transport_error(&1, :closed)},
        {:bad_response,
         fn conn ->
           conn
           |> Plug.Conn.put_resp_content_type("application/json")
           |> Plug.Conn.send_resp(200, "{" <> @key)
         end}
      ]

      for {reason, answer} <- cases do
        stub(answer)

        {{:error, error}, log} =
          with_all_logs(fn -> AshStoreroom.query(connection(), "query { shop }") end)

        assert error.reason == reason
        assert log =~ @shop
        refute log =~ @key
        refute inspect(error, structs: false) =~ @key
        refute Exception.message(error) =~ @key
      end
    end

    test "is not in the log when the failure itself quotes it" do
      # The HTTP client's own errors can name the header they refused.
      for failure <- [
            %RuntimeError{message: @key},
            %Req.HTTPError{protocol: :http1, reason: {:invalid_header_value, "x", @key}}
          ] do
        Process.put(FakeAdapter, failure)
        change_settings(TestApp, req_options: [adapter: FakeAdapter])

        {{:error, error}, log} =
          with_all_logs(fn -> AshStoreroom.query(connection(), "query { shop }") end)

        assert error.reason == :transport
        assert log =~ inspect(failure.__struct__)
        refute log =~ @key
      end
    end

    test "a key of the wrong kind is refused without printing it" do
      for key <- [{:ok, @key}, %{key: @key}, nil, ""] do
        error =
          assert_raise ArgumentError, fn ->
            AshStoreroom.query(%Connection{connection() | access_token: key}, "query { a }")
          end

        refute Exception.message(error) =~ @key
      end
    end

    test "is hidden when a connection or the settings are inspected" do
      assert inspect(connection()) =~ @shop
      refute inspect(connection()) =~ @key

      settings = AshStoreroom.App.settings!(TestApp)
      assert inspect(settings) =~ "test-client-id"
      refute inspect(settings) =~ TestApp.secret()
    end
  end

  describe "the API version" do
    defp version_answer(version) do
      fn conn ->
        conn
        |> Plug.Conn.put_resp_header("x-shopify-api-version", version)
        |> Req.Test.json(shop_answer())
      end
    end

    test "logs once when Shopify answers with another version than we asked for" do
      # A version no other test uses, because the log line is once per server.
      change_settings(TestApp, api_version: "2019-04")
      answers(List.duplicate(version_answer("2026-01"), 3))

      {_, log} =
        with_all_logs(fn ->
          for _ <- 1..3, do: AshStoreroom.query(connection(), "query { shop { name } }")
        end)

      assert length(String.split(log, "2026-01")) == 2
      assert log =~ "2019-04"
    end

    test "logs nothing when the versions agree" do
      answers([version_answer("2026-10")])

      {_, log} =
        with_all_logs(fn -> AshStoreroom.query(connection(), "query { shop { name } }") end)

      refute log =~ "version"
    end
  end
end
