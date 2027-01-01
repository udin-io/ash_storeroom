defmodule AshStoreroom.WebhooksTest do
  use AshStoreroom.StoreCase

  import ExUnit.CaptureIO
  import Plug.Conn

  alias AshStoreroom.{OtherTestWebhooks, TestReplica, TestWebhooks}
  alias AshStoreroom.Store.Info
  alias AshStoreroom.TestShops.{Delivery, Event, Product}
  alias AshStoreroom.Webhooks.{Fields, Prune, Shape, Worker}

  alias AshStoreroom.Webhooks.Plug, as: WebhooksPlug
  alias Ecto.Adapters.SQL.Sandbox

  @other "hats.myshopify.com"
  @plug WebhooksPlug.init(webhooks: TestWebhooks, at: "/webhooks/shopify")
  @plugs %{
    TestApp => @plug,
    OtherTestApp => WebhooksPlug.init(webhooks: OtherTestWebhooks, at: "/webhooks/shopify")
  }
  @documented "test/fixtures/webhook_fields.json" |> File.read!() |> JSON.decode!()
  @external_resource "test/fixtures/webhook_fields.json"

  # A body with every field Shopify documents for the topic.
  defp body(topic, changes \\ %{}) do
    @documented
    |> Map.fetch!(topic)
    |> Map.new(fn
      "id" ->
        {"id", 632_910_392}

      "shop_id" ->
        {"shop_id", 954_889}

      key when key in ["shop_domain", "myshopify_domain"] ->
        {key, @shop}

      key when key in ["product_listing", "scheduled_product_listing"] ->
        {key, listing(topic, "product_id")}

      "collection_listing" ->
        {"collection_listing", listing(topic, "collection_id")}

      "customer" ->
        {"customer", %{"id" => 7, "email" => "jane@example.com", "phone" => "555"}}

      key ->
        {key, "a #{key}"}
    end)
    |> Map.merge(changes)
  end

  defp listing(topic, id) do
    if String.ends_with?(topic, "/remove"), do: %{id => 1}, else: %{id => 1, "title" => "Boots"}
  end

  defp deliver(topic, body, opts) do
    raw = if is_binary(body), do: body, else: JSON.encode!(body)
    app = opts[:app] || TestApp

    opts =
      Keyword.merge(
        [
          shop: @shop,
          id: Ash.UUID.generate(),
          at: DateTime.utc_now(),
          headers: [],
          method: :post,
          path: "/webhooks/shopify"
        ],
        opts
      )

    [
      "x-shopify-topic": topic,
      "x-shopify-hmac-sha256": opts[:signature] || AshStoreroom.Test.sign(app, raw),
      "x-shopify-shop-domain": opts[:shop],
      "x-shopify-webhook-id": opts[:id],
      "x-shopify-triggered-at": DateTime.to_iso8601(opts[:at])
    ]
    |> Keyword.merge(opts[:headers])
    |> Enum.reject(fn {_name, value} -> value == nil end)
    |> Enum.reduce(Plug.Test.conn(opts[:method], opts[:path], raw), fn {name, value}, conn ->
      put_req_header(conn, to_string(name), value)
    end)
    |> WebhooksPlug.call(@plugs[app])
  end

  defp status(topic, body, opts \\ []), do: deliver(topic, body, opts).status

  defp jobs, do: all_enqueued(worker: Worker)

  # Delivers, runs the job it saved, and returns the job's result.
  defp deliver_and_run(topic, body, opts \\ []) do
    assert status(topic, body, opts) == 200
    [job] = jobs()
    result = perform_job(Worker, job.args)
    TestRepo.delete!(job)
    result
  end

  defp events, do: Ash.read!(Event, authorize?: false)
  defp products(store), do: Ash.read!(Product, authorize?: false, tenant: store.id)

  defp nothing_saved do
    assert jobs() == []
    assert Ash.read!(Delivery, authorize?: false) == []
  end

  # Makes the test action do `how`: fail that way, or call a function.
  defp in_action(how) do
    on_exit(fn -> Application.delete_env(:ash_storeroom, :fail_events) end)
    Application.put_env(:ash_storeroom, :fail_events, how)
  end

  # The locks this database connection holds. A test's transaction keeps each
  # one, so a test that looks at them signs no store in.
  defp locks do
    %{rows: [[count]]} =
      TestRepo.query!(
        "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory' AND pid = pg_backend_pid()"
      )

    count
  end

  defp uninstall_time(seconds), do: DateTime.add(DateTime.utc_now(), seconds)

  describe "the signature" do
    test "a wrong or missing one gets 401 and saves nothing, the right one 200 and one job" do
      body = JSON.encode!(body("products/update"))

      assert status("products/update", body, signature: Base.encode64("wrong")) == 401
      assert status("products/update", body, headers: ["x-shopify-hmac-sha256": nil]) == 401

      signed_by_other = AshStoreroom.Test.sign(OtherTestApp, body)
      assert status("products/update", body, signature: signed_by_other) == 401

      signature = AshStoreroom.Test.sign(TestApp, body)
      assert status("products/update", body <> " ", signature: signature) == 401
      nothing_saved()

      assert status("products/update", body, signature: signature) == 200
      assert [_] = jobs()
      assert [_] = Ash.read!(Delivery, authorize?: false)
    end

    test "an app with no secret answers 500 and saves nothing" do
      for secret <- [nil, "", "short"] do
        change_settings(TestApp, client_secret: secret)
        signature = AshStoreroom.Hmac.sign(secret || "", "{}")
        assert status("products/update", "{}", signature: signature) == 500
      end

      nothing_saved()
    end
  end

  describe "the request" do
    test "a signed body that is not a JSON object gets 401" do
      for body <- ["[]", ~s([{"id": 1}]), "null", "1", "id=1", "", ~s({"id": 1)] do
        assert status("products/update", body) == 401, body
      end

      nothing_saved()
    end

    test "a signed body that does not start with { gets 401" do
      body = JSON.encode!(body("products/update"))

      for before <- [" ", "\n", "\uFEFF"] do
        assert status("products/update", before <> body) == 401, inspect(before)
      end

      nothing_saved()
      assert status("products/update", body) == 200
    end

    test "a missing or doubled header gets 400" do
      body = body("products/update")

      for name <- [:"x-shopify-topic", :"x-shopify-webhook-id", :"x-shopify-shop-domain"] do
        assert status("products/update", body, headers: [{name, nil}]) == 400
      end

      assert status("products/update", body, shop: "evil.com") == 400
      nothing_saved()
    end

    test "a body over the limit gets 413, and one within it passes" do
      at_limit = ~s({"id": "#{String.duplicate("a", 2_000_000 - 10)}"})
      assert byte_size(at_limit) == 2_000_000 - 10 + 10
      assert status("products/update", at_limit) == 200
      assert status("products/update", at_limit <> " ") == 413
    end

    test "only a POST to the path is answered" do
      assert status("products/update", "{}", method: :get) == 405
      conn = deliver("products/update", "{}", path: "/webhooks")
      refute conn.halted
      refute conn.status
    end

    test "a body that Plug.Parsers read first gets 500, and the log says why" do
      {conn, log} =
        with_log(fn ->
          :post
          |> Plug.Test.conn("/webhooks/shopify", "{}")
          |> Map.put(:body_params, %{})
          |> WebhooksPlug.call(@plug)
        end)

      assert conn.status == 500
      assert log =~ "before Plug.Parsers"
    end

    test "a topic nobody listed gets 200, and the log names it" do
      {status, log} = with_all_logs(fn -> status("themes/publish", body("themes/publish")) end)
      assert status == 200
      assert log =~ "themes/publish"
      nothing_saved()
    end
  end

  describe "the store in the body" do
    test "a body of one store with the header of another is refused" do
      for topic <- ["app/uninstalled", "shop/update", "customers/redact", "shop/redact"] do
        assert status(topic, body(topic), shop: @other) == 401, topic
        assert status(topic, body(topic)) == 200, topic
      end

      assert length(jobs()) == 4
    end

    test "uninstall and privacy topics need a store in the body" do
      for topic <- ["app/uninstalled" | Shape.privacy_topics()] do
        body = Map.drop(body(topic), ["shop_domain", "myshopify_domain"])
        assert status(topic, body) == 401, topic
        assert status(topic, Map.put(body, "shop_domain", nil)) == 401, topic
      end

      nothing_saved()
    end

    test "the action hears whether the body named the store" do
      install!("one")
      assert :ok = deliver_and_run("orders/create", body("orders/create"))
      assert :ok = deliver_and_run("shop/update", body("shop/update"))

      assert %{"orders/create" => false, "shop/update" => true} =
               Map.new(events(), &{&1.topic, &1.store_in_body?})
    end
  end

  describe "a signed body sent again under another topic" do
    test "a product update sent as products/delete deletes nothing, and a real delete does" do
      store = install!("one")
      update = body("products/update", %{"title" => "Boots"})
      assert :ok = deliver_and_run("products/update", update)
      assert [%{title: "Boots"}] = products(store)

      assert status("products/delete", update) == 401
      assert jobs() == []
      assert [_] = products(store)

      assert :ok = deliver_and_run("products/delete", body("products/delete"))
      assert [] = products(store)
    end

    test "one privacy body does not pass for another, nor for an uninstall" do
      topics = ["app/uninstalled" | Shape.privacy_topics()]

      for sent <- topics, topic <- topics -- [sent] do
        assert status(topic, body(sent)) == 401, "#{sent} as #{topic}"
      end

      nothing_saved()
    end

    test "every documented body fits its own topic, and the small ones only that" do
      for {topic, _fields} <- @documented do
        assert {:ok, _} = Shape.check(topic, @shop, body(topic)), topic
      end

      siblings = ["create", "update", "connect"]

      for topic <- Shape.small_topics(),
          sibling <- siblings,
          full = String.replace(topic, ~r{/.*}, "/" <> sibling),
          is_map_key(@documented, full) do
        assert Shape.check(topic, @shop, body(full)) == :error, "#{full} as #{topic}"
      end
    end
  end

  test "a full listing sent as its removal is refused, and the removal passes" do
    for {topic, wrapper, id} <- [
          {"product_listings/remove", "product_listing", "product_id"},
          {"collection_listings/remove", "collection_listing", "collection_id"},
          {"scheduled_product_listings/remove", "scheduled_product_listing", "product_id"}
        ] do
      assert status(topic, %{wrapper => %{id => 1}}) == 200
      assert status(topic, %{wrapper => %{id => 1, "title" => "Boots"}}) == 401
      assert status(topic, %{"id" => 1}) == 401
    end
  end

  describe "a repeated delivery" do
    test "the same delivery twice runs the action once" do
      install!("one")

      for _ <- 1..2 do
        assert status("orders/create", body("orders/create"), id: "delivery-1") == 200
      end

      assert [job] = jobs()
      assert :ok = perform_job(Worker, job.args)
      assert [_] = events()

      assert status("orders/create", body("orders/create"), id: "delivery-2") == 200
      assert length(jobs()) == 2
    end

    test "the delivery record needs the repo that Oban uses" do
      start_supervised!(TestReplica)
      :ok = Sandbox.checkout(TestReplica)
      start_supervised!({Oban, name: ReplicaOban, repo: TestReplica, testing: :manual})
      change_settings(TestApp, oban: ReplicaOban)

      assert_raise ArgumentError, ~r/needs the repo that Oban uses/, fn ->
        deliver("orders/create", body("orders/create"), [])
      end

      nothing_saved()
    end

    test "the job goes to the app's queue" do
      change_settings(TestApp, queue: :shopify)
      assert status("orders/create", body("orders/create")) == 200
      assert [%{queue: "shopify"}] = jobs()
    end

    test "a job that cannot be saved leaves no record behind" do
      TestRepo.query!("ALTER TABLE oban_jobs ADD CONSTRAINT refuse_all CHECK (false) NOT VALID")

      assert_raise Ash.Error.Unknown, fn ->
        deliver("orders/create", body("orders/create"), id: "delivery-1")
      end

      TestRepo.query!("ALTER TABLE oban_jobs DROP CONSTRAINT refuse_all")
      nothing_saved()
      assert status("orders/create", body("orders/create"), id: "delivery-1") == 200
      assert [_] = jobs()
    end
  end

  describe "what reaches the job table" do
    test "only the fields the app names, changed by its transform" do
      order =
        body("orders/create", %{
          "id" => 5,
          "note" => "ring twice",
          "line_items" => [%{"sku" => "S1", "name" => "gift for Jane"}, %{"name" => "no sku"}]
        })

      assert status("orders/create", order) == 200

      %{rows: [[args]]} = TestRepo.query!("SELECT args::text FROM oban_jobs")
      args = JSON.decode!(args)
      hash = :sha256 |> :crypto.hash("jane@example.com") |> Base.encode16(case: :lower)

      assert args["payload"] == %{
               "id" => 5,
               "customer" => %{"email" => hash},
               "line_items" => [%{"sku" => "S1"}, %{}]
             }

      refute inspect(args) =~ "jane"
      refute inspect(args) =~ "Jane"

      # Everything else in the job, so a new key here is a choice.
      assert args |> Map.delete("payload") |> Map.keys() |> Enum.sort() ==
               ~w(shop_domain store_in_body topic triggered_at webhooks)
    end

    test "a topic without fields keeps nothing" do
      assert status("shop/redact", body("shop/redact")) == 200
      assert [%{args: %{"payload" => payload}}] = jobs()
      assert payload == %{}
    end

    test "a transform that returns no map is an error, and nothing is saved" do
      assert_raise RuntimeError, ~r{orders/paid did not return a map}, fn ->
        deliver("orders/paid", %{"id" => 1}, app: OtherTestApp)
      end

      nothing_saved()
    end

    test "a value with a character Postgres refuses is saved without it" do
      assert status("products/update", ~S({"id": 1, "title": "Bo\u0000ots"})) == 200
      assert [%{args: %{"payload" => %{"id" => 1, "title" => "Boots"}}}] = jobs()
    end

    test "a path that goes deeper than the body keeps nothing of the value" do
      assert Fields.take(%{"customer" => "jane@example.com"}, ["customer.id"]) ==
               %{"customer" => nil}

      assert Fields.take(%{"a" => %{"b" => %{"c" => 1, "d" => 2}}, "e" => 3}, ["a.b.c", "x.y"]) ==
               %{"a" => %{"b" => %{"c" => 1}}}

      assert Fields.take(%{"a" => %{"b" => 1, "c" => 2}}, ["a.b", "a"]) ==
               %{"a" => %{"b" => 1, "c" => 2}}
    end
  end

  describe "the action" do
    test "a webhook that waited while the store got new keys still runs" do
      store = install!("one")
      assert status("products/update", body("products/update")) == 200
      [job] = jobs()

      keys = fn -> {:ok, keys_answer("two")} end
      assert {:ok, _} = AshStoreroom.store_tokens(TestApp, @shop, keys)
      assert %{access_token: "shpat_access_of_two"} = row()

      assert :ok = perform_job(Worker, job.args)
      assert [_] = products(store)
    end

    test "a waiting job whose topic the app no longer lists is cancelled" do
      install!("one")
      assert status("orders/create", body("orders/create")) == 200
      [job] = jobs()

      assert {:cancel, reason} = perform_job(Worker, %{job.args | "topic" => "orders/paid"})
      assert reason =~ "orders/paid"
      assert [] = events()
    end

    test "a webhook from before the store signed in changes nothing" do
      store = install!("one")
      update = body("products/update")
      assert :ok = deliver_and_run("products/update", update, at: uninstall_time(-60))
      assert [] = products(store)

      assert :ok =
               deliver_and_run("products/update", update,
                 headers: ["x-shopify-triggered-at": nil]
               )

      assert [_] = products(store)
    end

    test "a store that is gone, or never came, gets no store action" do
      assert :ok = deliver_and_run("orders/create", body("orders/create"))
      install!("one")
      {:ok, _} = AshStoreroom.uninstall(TestApp, @shop)
      assert :ok = deliver_and_run("orders/create", body("orders/create"), at: uninstall_time(1))
      assert [] = events()
    end

    test "for one store it cannot reach another store's rows" do
      shoes = install!("one")
      hats = install!("two", shop: @other)

      assert :ok =
               deliver_and_run("products/update", body("products/update", %{"title" => "Boots"}))

      # The same product id, sent by the other store.
      assert :ok = deliver_and_run("products/delete", body("products/delete"), shop: @other)
      assert [%{title: "Boots"}] = products(shoes)

      assert :ok =
               deliver_and_run("products/update", body("products/update", %{"title" => "Cap"}),
                 shop: @other
               )

      assert [%{title: "Boots"}] = products(shoes)
      assert [%{title: "Cap"}] = products(hats)
    end

    test "nobody else can run the library's actions or the ones it guards" do
      store = install!("one")
      attrs = %{webhook_id: "1", topic: "a/b", shop_domain: @shop}
      actor = AshStoreroom.Actor.new(TestApp, @shop, store)
      assert status("orders/create", body("orders/create")) == 200
      [delivery] = Ash.read!(Delivery)

      for actor <- [nil, actor, %{admin: true}] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 Delivery
                 |> Ash.Changeset.for_create(:record, attrs, actor: actor)
                 |> Ash.create()

        assert {:error, %Ash.Error.Forbidden{}} =
                 Delivery |> Ash.Query.for_read(:storeroom_read, %{}, actor: actor) |> Ash.read()

        assert {:error, %Ash.Error.Forbidden{}} =
                 delivery |> Ash.Changeset.for_destroy(:prune, %{}, actor: actor) |> Ash.destroy()

        assert {:error, %Ash.Error.Forbidden{}} =
                 Event |> Ash.Changeset.for_create(:write, %{}, actor: actor) |> Ash.create()
      end
    end

    test "a failure is tried again and keeps the shopper out of the error and the log" do
      install!("one")

      for {how, says} <- [
            error: "InvalidAttribute on payload",
            raise: "binary_to_existing_atom/1",
            throw: "throw",
            exit: "exit: noproc in GenServer.call/3"
          ] do
        in_action(how)

        {result, log} =
          with_all_logs(fn -> deliver_and_run("orders/create", body("orders/create")) end)

        assert {:error, error} = result
        assert error =~ says
        refute error =~ "jane"
        refute log =~ "jane@"
      end

      assert [] = events()
    end
  end

  test "an action runs with the tenant the store resource names" do
    store = install!("one", app: OtherTestApp)
    assert Info.tenant(store) == store.workspace_id
    assert store |> Map.put(:__struct__, Store) |> Info.tenant() == store.id
  end

  describe "app/uninstalled" do
    test "runs the app's action, clears the keys and tells the listeners" do
      install!("one")
      assert :ok = deliver_and_run("app/uninstalled", body("app/uninstalled"))
      assert %{status: :uninstalled, access_token: nil} = row()
      assert [%{topic: "app/uninstalled", payload: payload}] = events()
      assert payload == %{}
      assert "uninstalled #{@shop}" in notes()

      # A second one, with another delivery id, finds nothing to do.
      assert :ok = deliver_and_run("app/uninstalled", body("app/uninstalled"))
      assert [_] = events()
    end

    test "from before a reinstall leaves the new keys alone" do
      install!("one")

      assert :ok =
               deliver_and_run("app/uninstalled", body("app/uninstalled"),
                 at: uninstall_time(-60)
               )

      assert %{status: :active, access_token: "shpat_access_of_one"} = row()
      assert [] = events()
    end

    test "whose reinstall came first leaves the new keys alone" do
      # The app never saw the store leave, so its install began long ago.
      install!("one")
      left_at = DateTime.utc_now()
      keys = fn -> {:ok, keys_answer("two")} end
      assert {:ok, _} = AshStoreroom.store_tokens(TestApp, @shop, keys)

      assert :ok = deliver_and_run("app/uninstalled", body("app/uninstalled"), at: left_at)
      assert %{status: :active, access_token: "shpat_access_of_two"} = row()
      assert {:ok, %{status: :active}} = AshStoreroom.uninstall(TestApp, @shop, left_at)
      assert {:ok, %{status: :uninstalled}} = AshStoreroom.uninstall(TestApp, @shop)
    end

    test "when the app's action fails, the store is marked after the last try" do
      for how <- [:error, :raise, :exit] do
        install!("one")
        in_action(how)
        at = uninstall_time(60)
        assert status("app/uninstalled", body("app/uninstalled"), at: at) == 200
        [job] = jobs()

        assert {:error, _} = perform_job(Worker, job.args, attempt: 1)
        assert %{status: :active} = row()
        assert {:error, _} = perform_job(Worker, job.args, attempt: 10)
        assert %{status: :uninstalled, uninstalled_at: ^at} = row()
        TestRepo.delete!(job)
      end
    end

    test "an app that does not list it still loses the store's keys" do
      install!("one", app: OtherTestApp)

      assert status("app/uninstalled", body("app/uninstalled"), app: OtherTestApp) == 200
      assert [%{args: %{"payload" => payload} = args}] = jobs()
      assert payload == %{}

      assert :ok = perform_job(Worker, args)
      assert %{status: :uninstalled} = row(OtherTestApp)
    end

    test "the app's action runs inside the store's lock" do
      Ash.Seed.seed!(Store, %{shop_domain: @shop, status: :active})
      test = self()
      in_action(fn -> send(test, {:locks, locks()}) end)

      assert :ok = deliver_and_run("orders/create", body("orders/create"))
      assert_received {:locks, 0}
      assert :ok = deliver_and_run("app/uninstalled", body("app/uninstalled"))
      assert_received {:locks, 1}
    end
  end

  describe "the privacy topics" do
    test "a customer request from before the store signed in still runs, marked stale" do
      install!("one")

      for topic <- ["customers/redact", "customers/data_request"] do
        assert :ok = deliver_and_run(topic, body(topic), at: uninstall_time(-60))
      end

      assert [%{stale?: true}, %{stale?: true}] = events()
      assert :ok = deliver_and_run("customers/redact", body("customers/redact"))
      assert [_] = Enum.reject(events(), & &1.stale?)
    end

    test "a request for a store with no row runs" do
      for topic <- Shape.privacy_topics(), do: assert(:ok = deliver_and_run(topic, body(topic)))
      assert events() |> Enum.map(& &1.topic) |> Enum.sort() == Shape.privacy_topics()
    end

    test "shop/redact runs inside the store's lock" do
      test = self()
      in_action(fn -> send(test, {:locks, locks()}) end)
      assert :ok = deliver_and_run("customers/redact", body("customers/redact"))
      assert_received {:locks, 0}
      assert :ok = deliver_and_run("shop/redact", body("shop/redact"))
      assert_received {:locks, 1}
    end

    test "shop/redact erases nothing for a store that came back, and runs for one that is gone" do
      install!("one")

      {result, log} =
        with_all_logs(fn -> deliver_and_run("shop/redact", body("shop/redact")) end)

      assert result == :ok
      assert log =~ "Nothing was erased"
      assert [] = events()

      {:ok, _} = AshStoreroom.uninstall(TestApp, @shop)
      assert :ok = deliver_and_run("shop/redact", body("shop/redact"))
      assert [%{topic: "shop/redact", shop_domain: @shop}] = events()
    end
  end

  test "the job reads the store from the database the app writes to" do
    # The second repo's connection does not see the test's rows, like a replica
    # that is behind.
    start_supervised!(TestReplica)
    :ok = Sandbox.checkout(TestReplica)
    install!("one", app: OtherTestApp)
    Application.put_env(:ash_storeroom, :replica, TestReplica)
    on_exit(fn -> Application.delete_env(:ash_storeroom, :replica) end)

    assert :ok = deliver_and_run("orders/create", body("orders/create"), app: OtherTestApp)
    assert [_] = events()
    assert :ok = deliver_and_run("shop/redact", body("shop/redact"), app: OtherTestApp)
    assert [_] = events()
  end

  describe "the daily cleanup" do
    test "deletes more records than one statement takes" do
      TestRepo.query!("""
      INSERT INTO webhook_deliveries (webhook_id, topic, shop_domain, inserted_at)
      SELECT 'old-' || n, 'orders/create', 'shoes.myshopify.com', now() - interval '31 days'
      FROM generate_series(1, 5001) AS n
      """)

      assert :ok = perform_job(Prune, %{webhooks: inspect(TestWebhooks)})
      assert [] = Ash.read!(Delivery, authorize?: false)
    end

    test "deletes records older than 30 days and keeps the rest" do
      for {id, days} <- [{"old", 31}, {"new", 29}] do
        assert status("orders/create", body("orders/create"), id: id) == 200

        TestRepo.query!(
          "UPDATE webhook_deliveries SET inserted_at = $1 WHERE webhook_id = $2",
          [DateTime.add(DateTime.utc_now(), -days, :day), id]
        )
      end

      assert :ok = perform_job(Prune, %{webhooks: inspect(TestWebhooks)})
      assert [%{webhook_id: "new"}] = Ash.read!(Delivery, authorize?: false)
    end

    test "a job that names something else than a webhooks module fails" do
      for worker <- [Prune, Worker] do
        assert_raise ArgumentError, ~r/does not use AshStoreroom.Webhooks/, fn ->
          perform_job(worker, %{webhooks: "AshStoreroom.TestApp"})
        end

        assert_raise ArgumentError, fn ->
          perform_job(worker, %{webhooks: "No.Such.Webhooks"})
        end
      end
    end
  end

  describe "a module that lists its topics wrong" do
    defp define(name, lines) do
      Code.eval_quoted(
        quote do
          defmodule unquote(Module.concat(__MODULE__, name)) do
            use AshStoreroom.Webhooks

            webhooks do
              app(AshStoreroom.TestApp)
              delivery AshStoreroom.TestShops.Delivery
              unquote_splicing(lines)
            end
          end
        end
      )
    end

    defp privacy(topics) do
      for topic <- topics do
        quote do: privacy(unquote(topic), AshStoreroom.TestShops.Event, :write)
      end
    end

    test "does not compile without customers/redact, and the error names it" do
      assert_raise Spark.Error.DslError, ~r{customers/redact}, fn ->
        define(NoRedact, privacy(["customers/data_request", "shop/redact"]))
      end

      assert {_, _} = define(All, privacy(Shape.privacy_topics()))
    end

    test "gets a warning that names an action that does not exist, or cannot run" do
      for action <- [:no_such_action, :read] do
        line = quote do: on("orders/create", AshStoreroom.TestShops.Event, unquote(action))

        said =
          capture_io(:stderr, fn ->
            define(:"Bad#{action}", [line | privacy(Shape.privacy_topics())])
          end)

        assert said =~ "no create action or generic action named #{inspect(action)}"
      end
    end

    test "does not compile with a topic twice" do
      twice =
        for _ <- 1..2 do
          quote do: on("orders/create", AshStoreroom.TestShops.Event, :write)
        end

      assert_raise Spark.Error.DslError, fn ->
        define(Twice, twice ++ privacy(Shape.privacy_topics()))
      end
    end
  end
end
