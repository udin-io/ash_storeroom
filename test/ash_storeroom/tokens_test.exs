defmodule AshStoreroom.TokensTest do
  use AshStoreroom.StoreCase

  alias AshStoreroom.Store.Internal
  alias AshStoreroom.Workers.KeepAlive
  alias Ecto.Adapters.SQL.Sandbox

  @mutation "mutation { tagsAdd { userErrors { message } } }"
  @query "query { shop { name } }"

  defp id_token(shop \\ @shop, claims \\ %{}),
    do: AshStoreroom.Test.id_token(TestApp, shop, claims)

  describe "install/4" do
    test "trades the page's token for keys and saves the store" do
      shopify("one")
      token = id_token()

      assert {:ok, %Store{shop_domain: @shop, status: :active}} =
               AshStoreroom.install(TestApp, token)

      assert_received {:token_request, @shop, params}
      assert params["subject_token"] == token
      assert params["grant_type"] == "urn:ietf:params:oauth:grant-type:token-exchange"
      assert params["subject_token_type"] == "urn:ietf:params:oauth:token-type:id_token"

      assert params["requested_token_type"] ==
               "urn:shopify:params:oauth:token-type:offline-access-token"

      assert params["expiring"] == "1"
      assert params["client_id"] == "test-client-id"
      assert params["client_secret"] == TestApp.secret()

      row = row()
      assert row.access_token == "shpat_access_of_one"
      assert row.refresh_token == "shprt_refresh_of_one"
      assert_in_delta DateTime.diff(row.access_token_expires_at, DateTime.utc_now()), 3600, 5

      assert_in_delta DateTime.diff(row.refresh_token_expires_at, DateTime.utc_now()),
                      7_776_000,
                      5
    end

    test "a store whose keys work is not signed in again" do
      install!("one")

      assert {:ok, %Store{shop_domain: @shop}} = AshStoreroom.install(TestApp, id_token())
      refute_received {:token_request, _, _}
    end

    test "a store whose refresh token is dead or almost over is signed in again" do
      for columns <- [
            [needs_reopen_at: DateTime.utc_now()],
            [refresh_token_expires_at: from_now(3600)],
            [refresh_token_expires_at: nil]
          ] do
        "one" |> install!() |> set(columns)
        shopify("two")

        assert {:ok, _} = AshStoreroom.install(TestApp, id_token())
        assert %{access_token: "shpat_access_of_two", needs_reopen_at: nil} = row()
        set(row(), needs_reopen_at: DateTime.utc_now())
      end
    end

    test "a token the library refuses reaches neither Shopify nor the database" do
      shopify("one")

      for {token, reason} <- [
            {nil, :invalid_token},
            {id_token(@shop, %{"exp" => 1}), :expired_token},
            {id_token(@shop, %{"aud" => "other-client-id"}), :invalid_token},
            {id_token("evil.com"), :invalid_token}
          ] do
        assert {:error, %Error{reason: ^reason}} = AshStoreroom.install(TestApp, token)
      end

      refute_received {:token_request, _, _}
      assert [] = Ash.read!(Store, authorize?: false)
    end

    test "a token Shopify refuses saves nothing" do
      shopify(fn conn, _ ->
        Plug.Conn.send_resp(conn, 400, ~s({"error":"invalid_subject_token"}))
      end)

      assert {:error, %Error{reason: :invalid_token}} = AshStoreroom.install(TestApp, id_token())
      assert [] = Ash.read!(Store, authorize?: false)
    end

    test "an answer without both keys and both end dates saves nothing" do
      for missing <- ~w(access_token refresh_token expires_in refresh_token_expires_in) do
        shopify(fn conn, _ -> Req.Test.json(conn, Map.delete(keys_answer("one"), missing)) end)
        assert {:error, %Error{reason: :bad_response}} = AshStoreroom.install(TestApp, id_token())
      end

      assert [] = Ash.read!(Store, authorize?: false)
    end

    test "each app keeps its own store and its own keys" do
      install!("one")
      install!("other", app: OtherTestApp)

      assert row().access_token == "shpat_access_of_one"
      assert row(OtherTestApp).access_token == "shpat_access_of_other"
    end
  end

  describe "the app's own part of install" do
    test "gets its inputs, its arguments and the staff member, in the same transaction" do
      input = %{plan: "free", workspace_name: "Shoes"}
      store = install!("one", app: OtherTestApp, input: input)

      assert store.plan == "free"
      assert store.workspace_id
      assert "Shoes by 1" in notes()
    end

    test "when it fails, no key is saved" do
      shopify("one", &shop_answer/1, OtherTestApp)
      token = AshStoreroom.Test.id_token(OtherTestApp, @shop)

      assert {:error, %Ash.Error.Invalid{}} =
               AshStoreroom.install(OtherTestApp, token, %{workspace_name: "fails"})

      assert_received {:token_request, _, _}
      assert [] = Ash.read!(LegacyStore, authorize?: false)
      assert notes() == []

      assert {:ok, _} = AshStoreroom.install(OtherTestApp, token, %{workspace_name: "works"})
    end

    test "a store that comes back keeps what the app made for it" do
      first = install!("one", app: OtherTestApp)
      {:ok, _} = AshStoreroom.uninstall(OtherTestApp, @shop)
      again = install!("two", app: OtherTestApp, input: %{plan: "paid"})

      assert again.id == first.id
      assert again.workspace_id == first.workspace_id
      assert again.plan == "paid"
    end

    test "a status of the app's own survives a new sign-in" do
      store = install!("one", app: OtherTestApp)
      {:ok, _} = store |> Ash.Changeset.for_update(:register_pixel) |> Ash.update()
      set(store, needs_reopen_at: DateTime.utc_now())

      assert install!("two", app: OtherTestApp).status == :pixel_registered
    end
  end

  describe "a row that changes while the library works" do
    test "a status the app sets while Shopify answers is kept" do
      store = install!("one", app: OtherTestApp)
      set(store, needs_reopen_at: DateTime.utc_now())

      shopify(
        fn conn, _ ->
          {:ok, _} = store |> Ash.Changeset.for_update(:register_pixel) |> Ash.update()
          Req.Test.json(conn, keys_answer("two"))
        end,
        &shop_answer/1,
        OtherTestApp
      )

      token = AshStoreroom.Test.id_token(OtherTestApp, @shop)
      assert {:ok, %{status: :pixel_registered}} = AshStoreroom.install(OtherTestApp, token)
      assert row(OtherTestApp).status == :pixel_registered
    end

    # The sandbox gives the second repo a connection that does not see the
    # test's rows, like a replica that is behind.
    test "under the lock the library reads from the database it writes to" do
      start_supervised!(AshStoreroom.TestReplica)
      :ok = Sandbox.checkout(AshStoreroom.TestReplica)
      first = install!("one", app: OtherTestApp)

      Application.put_env(:ash_storeroom, :replica, AshStoreroom.TestReplica)
      on_exit(fn -> Application.delete_env(:ash_storeroom, :replica) end)

      assert {:error, %Error{reason: :not_installed}} =
               AshStoreroom.fetch_store(OtherTestApp, @shop)

      keys = fn -> {:ok, keys_answer("two")} end
      assert {:ok, second} = AshStoreroom.store_tokens(OtherTestApp, @shop, keys)
      assert second.workspace_id == first.workspace_id
      assert {:ok, %{status: :uninstalled}} = AshStoreroom.uninstall(OtherTestApp, @shop)
    end
  end

  describe "query/3 with a store" do
    test "uses the stored key" do
      store = install!("one")
      assert {:ok, %{"shop" => %{"name" => "Shoes"}}} = AshStoreroom.query(store, @query)
      assert_received {:api_request, @shop, "shpat_access_of_one"}
      refute_received {:token_request, _, _}
    end

    test "renews a key with less than 5 minutes left before it asks" do
      store = install!("one")
      shopify("two")

      set(store, access_token_expires_at: from_now(320))
      assert {:ok, _} = AshStoreroom.query(store, @query)
      refute_received {:token_request, _, _}

      set(store, access_token_expires_at: from_now(290))
      assert {:ok, _} = AshStoreroom.query(store, @query)

      assert_received {:token_request, @shop, params}
      assert params["grant_type"] == "refresh_token"
      assert params["refresh_token"] == "shprt_refresh_of_one"
      assert params["client_secret"] == TestApp.secret()
      assert_received {:api_request, @shop, "shpat_access_of_one"}
      assert_received {:api_request, @shop, "shpat_access_of_two"}

      assert %{access_token: "shpat_access_of_two", refresh_token: "shprt_refresh_of_two"} = row()
    end

    test "a key with no end date is renewed, not used for ever" do
      store = "one" |> install!() |> set(access_token_expires_at: nil)
      shopify("two")

      assert {:ok, _} = AshStoreroom.query(store, @query)
      assert_received {:api_request, @shop, "shpat_access_of_two"}
    end

    test "a query Shopify refuses with a 401 gets a new key and one more try" do
      store = install!("one")

      shopify("two", fn conn ->
        if Plug.Conn.get_req_header(conn, "x-shopify-access-token") == ["shpat_access_of_two"],
          do: shop_answer(conn),
          else: Plug.Conn.send_resp(conn, 401, "")
      end)

      assert {:ok, %{"shop" => _}} = AshStoreroom.query(store, @query)
      assert_received {:api_request, _, "shpat_access_of_one"}
      assert_received {:api_request, _, "shpat_access_of_two"}

      # The second refusal is final.
      shopify("three", &Plug.Conn.send_resp(&1, 401, ""))
      assert {:error, %Error{reason: :unauthorized}} = AshStoreroom.query(store, @query)
      assert_received {:api_request, _, "shpat_access_of_two"}
      assert_received {:api_request, _, "shpat_access_of_three"}
      refute_received {:api_request, _, _}
    end

    test "a mutation Shopify refuses with a 401 is not sent again" do
      store = install!("one")
      shopify("two", &Plug.Conn.send_resp(&1, 401, ""))

      assert {:error, %Error{reason: :unauthorized}} = AshStoreroom.query(store, @mutation)
      assert_received {:api_request, _, "shpat_access_of_one"}
      refute_received {:api_request, _, _}
      # The next call gets a key that may work.
      assert row().access_token == "shpat_access_of_two"
    end

    test "a store that is gone or never came gets no call" do
      store = install!("one")
      {:ok, _} = AshStoreroom.uninstall(TestApp, @shop)

      assert {:error, %Error{reason: :not_installed}} = AshStoreroom.query(store, @query)

      assert {:error, %Error{reason: :not_installed}} =
               AshStoreroom.query(%{store | shop_domain: "hats.myshopify.com"}, @query)

      refute_received {:api_request, _, _}
      refute_received {:token_request, _, _}
    end

    test "each_page takes a store too" do
      store = install!("one")

      shopify("one", fn conn ->
        Req.Test.json(conn, %{
          "data" => %{
            "products" => %{"nodes" => [%{"id" => 1}], "pageInfo" => %{"hasNextPage" => false}}
          }
        })
      end)

      assert {:ok, [%{"id" => 1}]} =
               AshStoreroom.each_page(store, @query, ["products"], &{:ok, &1})
    end
  end

  describe "a refresh token Shopify no longer takes" do
    test "marks the store, keeps the row and asks Shopify once" do
      store = "one" |> install!() |> set(access_token_expires_at: from_now(-10))
      shopify(&dead_refresh_token/2)

      for _ <- 1..3 do
        assert {:error, %Error{reason: :needs_reopen}} = AshStoreroom.query(store, @query)
      end

      assert_received {:token_request, _, _}
      refute_received {:token_request, _, _}
      refute_received {:api_request, _, _}
      assert %{status: :active, needs_reopen_at: %DateTime{}} = row()

      # The next visit repairs it.
      install!("two")
      assert {:ok, _} = AshStoreroom.query(store, @query)
    end

    test "marks a store whose table allows no empty end date" do
      store = install!("one", app: OtherTestApp)
      set(store, token_ends_at: from_now(-10))
      shopify(&dead_refresh_token/2, &shop_answer/1, OtherTestApp)

      for _ <- 1..2 do
        assert {:error, %Error{reason: :needs_reopen}} = AshStoreroom.query(store, @query)
      end

      assert_received {:token_request, _, _}
      refute_received {:token_request, _, _}
      assert row(OtherTestApp).needs_reopen_at
    end

    test "either name Shopify gives a dead refresh token asks to open the app again" do
      # shopify.dev says `invalid_grant`. The library first knew the other name.
      for name <- ["invalid_grant", "invalid_request"] do
        store = "one" |> install!() |> set(access_token_expires_at: from_now(-10))

        shopify(fn conn, _params ->
          conn |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => name})
        end)

        assert {:error, %Error{reason: :needs_reopen}} = AshStoreroom.query(store, @query)
      end
    end

    test "stops a key that has not ended yet" do
      store = "one" |> install!() |> set(needs_reopen_at: DateTime.utc_now())
      assert {:error, %Error{reason: :needs_reopen}} = AshStoreroom.query(store, @query)
      refute_received {:api_request, _, _}
    end

    test "any other failure keeps the keys for the next try" do
      store = "one" |> install!() |> set(access_token_expires_at: from_now(-10))

      for answer <- [
            &(&1 |> Plug.Conn.put_status(401) |> Req.Test.json(%{"error" => "invalid_client"})),
            &Plug.Conn.send_resp(&1, 401, "<html>"),
            &Plug.Conn.send_resp(&1, 500, ""),
            &Req.Test.transport_error(&1, :timeout)
          ] do
        shopify(fn conn, _ -> answer.(conn) end)
        assert {:error, %Error{reason: reason}} = AshStoreroom.query(store, @query)
        assert reason in [:http, :transport]
        assert %{needs_reopen_at: nil, refresh_token: "shprt_refresh_of_one"} = row()
      end

      shopify("two")
      assert {:ok, _} = AshStoreroom.query(store, @query)
    end
  end

  describe "store_tokens/5" do
    test "saves keys from another sign-in, for a new store and for one we have" do
      for name <- ["one", "two"] do
        assert {:ok, %Store{status: :active}} =
                 AshStoreroom.store_tokens(TestApp, @shop, fn -> {:ok, keys_answer(name)} end)

        assert row().access_token == "shpat_access_of_#{name}"
        assert row().refresh_token == "shprt_refresh_of_#{name}"
      end

      assert notes() == ["installed #{@shop}"]
    end

    test "half a pair, an error and a wrong address save nothing" do
      install!("one")

      for {shop, answer, reason} <- [
            {@shop, {:ok, Map.delete(keys_answer("two"), "refresh_token")}, :bad_response},
            {@shop, {:error, %Error{reason: :http}}, :http},
            {"evil.com", {:ok, keys_answer("two")}, :invalid_shop}
          ] do
        assert {:error, %Error{reason: ^reason}} =
                 AshStoreroom.store_tokens(TestApp, shop, fn -> answer end)
      end

      assert row().access_token == "shpat_access_of_one"
    end
  end

  describe "uninstall/3" do
    test "clears the keys and says so once" do
      install!("one")
      assert {:ok, %Store{status: :uninstalled}} = AshStoreroom.uninstall(TestApp, @shop)
      assert {:ok, %Store{status: :uninstalled}} = AshStoreroom.uninstall(TestApp, @shop)

      assert %{rows: [[nil, nil, nil, nil]]} =
               TestRepo.query!(
                 "SELECT encrypted_access_token, encrypted_refresh_token, " <>
                   "access_token_expires_at, refresh_token_expires_at FROM stores"
               )

      assert notes() == ["installed #{@shop}", "uninstalled #{@shop}"]
      install!("two")
      assert List.last(notes()) == "reinstalled #{@shop}"
    end

    test "a table that allows no empty key keeps it, and the library stops using it" do
      store = install!("one", app: OtherTestApp)
      assert {:ok, %{status: :uninstalled}} = AshStoreroom.uninstall(OtherTestApp, @shop)

      assert %{access_token: "shpat_access_of_one", refresh_token: nil} = row(OtherTestApp)
      assert {:error, %Error{reason: :not_installed}} = AshStoreroom.query(store, @query)
    end

    test "news from before the last sign-in changes nothing" do
      install!("one")
      assert {:ok, %{status: :active}} = AshStoreroom.uninstall(TestApp, @shop, from_now(-60))
      assert row().access_token == "shpat_access_of_one"

      assert {:ok, %{status: :uninstalled}} = AshStoreroom.uninstall(TestApp, @shop, from_now(1))
    end
  end

  describe "who may change a store" do
    @private [
      install: :create,
      store_tokens: :update,
      uninstall: :update,
      require_reopen: :update
    ]

    test "nobody but the library runs its actions" do
      store = install!("one")
      other = install!("one", app: OtherTestApp)

      # `Store` has a policy that lets everyone do everything else.
      assert {:ok, [_]} = Ash.read(Store)

      for %resource{} = row <- [store, other],
          actor <- [
            nil,
            %{id: 1, role: :admin},
            %AshStoreroom.Actor{app: TestApp, shop_domain: @shop}
          ],
          {action, type} <- @private do
        subject = if type == :create, do: resource, else: row
        changeset = Ash.Changeset.new(subject)

        result =
          case type do
            :create ->
              changeset |> Ash.Changeset.for_create(action, %{}, actor: actor) |> Ash.create()

            :update ->
              changeset |> Ash.Changeset.for_update(action, %{}, actor: actor) |> Ash.update()
          end

        assert {:error, %Ash.Error.Forbidden{}} = result, "#{action} by #{inspect(actor)}"
      end

      for resource <- [Store, LegacyStore] do
        assert {:error, %Ash.Error.Forbidden{}} =
                 resource |> Ash.Query.for_read(:storeroom_read) |> Ash.read()
      end

      # The library's own calls are the control: they made both stores.
      assert {:ok, %{status: :uninstalled}} = AshStoreroom.uninstall(TestApp, @shop)
    end

    test "an action of the app that accepts everything changes none of its columns" do
      store = install!("one")

      for {name, value} <- [
            shop_domain: "evil.myshopify.com",
            status: :uninstalled,
            installed_at: nil,
            uninstalled_at: DateTime.utc_now(),
            needs_reopen_at: DateTime.utc_now()
          ] do
        assert {:error, %Ash.Error.Invalid{}} =
                 store |> Ash.Changeset.for_update(:update, %{name => value}) |> Ash.update()
      end

      assert %{status: :active, needs_reopen_at: nil} = row()
    end

    test "a caller's context cannot stand in for the library's" do
      shopify("one")
      context = %{private: %{ash_storeroom: nil}}
      assert {:ok, _} = AshStoreroom.install(TestApp, id_token(), %{}, context: context)
    end

    test "turning authorization off is not enough" do
      store = install!("one")

      for {action, :update} <- @private do
        assert {:error, %Ash.Error.Invalid{}} =
                 store |> Ash.Changeset.for_update(action) |> Ash.update(authorize?: false)
      end

      assert {:error, %Ash.Error.Invalid{}} =
               Store |> Ash.Changeset.for_create(:install) |> Ash.create(authorize?: false)

      assert row().access_token == "shpat_access_of_one"
    end
  end

  describe "a key at rest and on screen" do
    test "the row holds no readable key" do
      install!("one")
      %{rows: [row]} = TestRepo.query!("SELECT * FROM stores")
      text = inspect(row, limit: :infinity, printable_limit: :infinity)

      decoded =
        for value when is_binary(value) <- row, {:ok, raw} <- [Base.decode64(value)], do: raw

      assert decoded != []

      for key <- ["access_of_one", "refresh_of_one"] do
        refute text =~ key
        refute Enum.any?(decoded, &(&1 =~ key))
      end
    end

    test "a key keeps the column name the table already had" do
      install!("one", app: OtherTestApp)
      %{rows: [[value]]} = TestRepo.query!("SELECT token_ct FROM legacy_installations")
      assert AshStoreroom.TestVault.decrypt!(Base.decode64!(value)) =~ "shpat_access_of_one"
    end

    test "no inspect shows a key, with the keys loaded or not" do
      for store <- [install!("one"), row()] do
        refute inspect(store, limit: :infinity, printable_limit: :infinity) =~ "_of_one"
      end

      {:ok, keys} = AshStoreroom.Keys.from_response(keys_answer("one"), DateTime.utc_now())
      refute inspect(keys) =~ "_of_one"

      context = Internal.context(keys: keys, app: TestApp)
      refute inspect(context) =~ "_of_one"
    end

    test "no error and no log line holds a key or the client secret" do
      store = "one" |> install!() |> set(access_token_expires_at: from_now(-10))
      secrets = ["_of_one", "_of_two", TestApp.secret()]

      answers = [
        fn conn, _ -> Req.Test.json(conn, keys_answer("two", %{"expires_in" => nil})) end,
        fn conn, params -> conn |> Plug.Conn.put_status(500) |> Req.Test.json(params) end,
        fn conn, params -> conn |> Plug.Conn.put_status(401) |> Req.Test.json(params) end,
        fn conn, _ -> Req.Test.transport_error(conn, :closed) end,
        &dead_refresh_token/2
      ]

      for answer <- answers do
        shopify(answer)
        {result, log} = with_all_logs(fn -> AshStoreroom.query(store, @query) end)

        assert {:error, error} = result
        assert log =~ @shop

        for secret <- secrets do
          refute log =~ secret
          refute inspect(error, structs: false, limit: :infinity) =~ secret
        end
      end
    end

    test "a failed save shows no key" do
      token = AshStoreroom.Test.id_token(OtherTestApp, @shop)
      shopify("one", &shop_answer/1, OtherTestApp)

      {{:error, error}, log} =
        with_all_logs(fn ->
          AshStoreroom.install(OtherTestApp, token, %{workspace_name: "fails"})
        end)

      refute log =~ "_of_one"
      refute Exception.message(error) =~ "_of_one"
      refute inspect(error, limit: :infinity, printable_limit: :infinity) =~ "_of_one"
    end
  end

  describe "a resource that does not protect its keys" do
    defp define(name, opts) do
      Code.eval_quoted(
        quote do
          defmodule unquote(Module.concat(__MODULE__, name)) do
            use Ash.Resource,
              domain: nil,
              validate_domain_inclusion?: false,
              data_layer: unquote(Keyword.get(opts, :data_layer, AshPostgres.DataLayer)),
              authorizers: unquote(Keyword.get(opts, :authorizers, [Ash.Policy.Authorizer])),
              extensions: unquote(Keyword.get(opts, :extensions, [AshStoreroom.Store, AshCloak]))

            storeroom do
              app(AshStoreroom.TestApp)
            end

            attributes do
              uuid_primary_key :id
            end

            unquote(unless opts[:data_layer], do: postgres())
            unquote(opts[:body])
          end
        end
      )
    end

    defp postgres do
      quote do
        postgres do
          table "wrong"
          repo AshStoreroom.TestRepo
        end
      end
    end

    defp cloak(attributes) do
      quote do
        cloak do
          vault(AshStoreroom.TestVault)
          attributes(unquote(attributes))
        end
      end
    end

    test "does not compile, and the error names the key" do
      assert_raise Spark.Error.DslError, ~r/:refresh_token must be encrypted/, fn ->
        define(OnlyOne, body: cloak([:access_token]))
      end

      assert_raise Spark.Error.DslError, ~r/:access_token and :refresh_token must be enc/, fn ->
        define(NoCloak, extensions: [AshStoreroom.Store])
      end

      # `Store`, which these tests use, has both.
    end

    test "does not compile without policies" do
      assert_raise Spark.Error.DslError, ~r/Ash.Policy.Authorizer/, fn ->
        define(NoPolicies, authorizers: [], body: cloak([:access_token, :refresh_token]))
      end
    end
  end

  test "a public key or a text status does not compile" do
    for {attribute, error} <- [
          {quote(do: attribute(:access_token, :string, public?: true)),
           ~r/:access_token is `public/},
          {quote(do: attribute(:status, :string)), ~r/`status` holds atoms/}
        ] do
      body =
        quote do
          unquote(cloak([:access_token, :refresh_token]))

          attributes do
            unquote(attribute)
          end
        end

      assert_raise Spark.Error.DslError, error, fn -> define(Wrong, body: body) end
    end
  end

  test "a store that a webhook could not find does not compile" do
    for tenancy <- [
          quote(do: [strategy(:attribute), attribute(:id)]),
          quote(do: [strategy(:context), global?(true)])
        ] do
      body =
        quote do
          unquote(cloak([:access_token, :refresh_token]))

          multitenancy do
            (unquote_splicing(tenancy))
          end
        end

      assert_raise Spark.Error.DslError, ~r/global\? true/, fn -> define(Tenants, body: body) end
    end
  end

  test "a store without a Postgres table does not compile" do
    assert_raise Spark.Error.DslError, ~r/AshPostgres.DataLayer/, fn ->
      define(NoTable, data_layer: Ash.DataLayer.Ets, body: cloak([:access_token, :refresh_token]))
    end
  end

  describe "the daily job" do
    defp run_daily do
      assert :ok = perform_job(KeepAlive, %{app: inspect(TestApp)})
      jobs = all_enqueued(worker: KeepAlive)
      for job <- jobs, do: assert(:ok = perform_job(KeepAlive, job.args))
      jobs
    end

    test "renews a store 10 days from the end, and leaves the others" do
      soon = install!("soon", shop: "soon.myshopify.com")
      set(soon, refresh_token_expires_at: from_now(10, :day))
      later = install!("later", shop: "later.myshopify.com")
      set(later, refresh_token_expires_at: from_now(60, :day))
      gone = install!("gone", shop: "gone.myshopify.com")
      {:ok, _} = AshStoreroom.uninstall(TestApp, gone.shop_domain)
      dead = install!("dead", shop: "dead.myshopify.com")
      set(dead, refresh_token_expires_at: from_now(1, :day), needs_reopen_at: DateTime.utc_now())

      shopify("new")
      [job] = run_daily()

      assert job.args == %{"app" => inspect(TestApp), "shop_domain" => "soon.myshopify.com"}
      assert_received {:token_request, "soon.myshopify.com", _}
      refute_received {:token_request, _, _}
      assert row(TestApp, "soon.myshopify.com").access_token == "shpat_access_of_new"
      assert row(TestApp, "later.myshopify.com").access_token == "shpat_access_of_later"
    end

    test "a job for a store that no longer needs it does nothing" do
      install!("one")
      args = %{app: inspect(TestApp), shop_domain: @shop}
      assert :ok = perform_job(KeepAlive, args)
      refute_received {:token_request, _, _}
    end

    test "a failure is tried again, and a dead refresh token is not" do
      "one" |> install!() |> set(refresh_token_expires_at: from_now(10, :day))
      args = %{app: inspect(TestApp), shop_domain: @shop}

      shopify(fn conn, _ -> Plug.Conn.send_resp(conn, 500, "") end)
      assert {:error, %Error{reason: :http}} = perform_job(KeepAlive, args)

      shopify(&dead_refresh_token/2)
      assert :ok = perform_job(KeepAlive, args)
      assert row().needs_reopen_at
    end

    test "a job that names something else than an app fails" do
      for name <- ["AshStoreroom.TestRepo", "No.Such.App"] do
        assert_raise ArgumentError, fn -> perform_job(KeepAlive, %{app: name}) end
      end
    end

    test "renew_all renews every installed store, however new its keys are" do
      install!("one")
      install!("gone", shop: "gone.myshopify.com")
      {:ok, _} = AshStoreroom.uninstall(TestApp, "gone.myshopify.com")
      shopify("two")

      assert :ok = AshStoreroom.renew_all(TestApp)
      assert [job] = all_enqueued(worker: KeepAlive)
      assert :ok = perform_job(KeepAlive, job.args)
      assert row().access_token == "shpat_access_of_two"
    end
  end

  # The sandbox gives all processes one connection, which would hide a missing
  # lock. These tests use real connections and delete their rows by hand.
  describe "two processes at once" do
    @describetag :real_connections

    setup do
      :ok = Sandbox.checkout(TestRepo, sandbox: false)

      on_exit(fn ->
        :ok = Sandbox.checkout(TestRepo, sandbox: false)
        for table <- ~w(stores notes), do: TestRepo.query!("DELETE FROM #{table}")
        Sandbox.checkin(TestRepo)
      end)
    end

    # Answers token requests with keys named after their number. The first one
    # waits until the test sends `:answer`.
    defp slow_shopify do
      test = self()
      {:ok, count} = Agent.start_link(fn -> 0 end)

      Req.Test.stub(TestApp, fn conn ->
        n = Agent.get_and_update(count, &{&1 + 1, &1 + 1})

        if n == 1 do
          send(test, {:waiting, self()})
          assert_receive :answer, 5_000
        end

        Req.Test.json(conn, keys_answer("number_#{n}"))
      end)

      count
    end

    defp in_task(fun) do
      test = self()

      Task.async(fn ->
        :ok = Sandbox.checkout(TestRepo, sandbox: false)
        Req.Test.allow(TestApp, test, self())
        fun.()
      end)
    end

    test "two processes renew once and both get the new key" do
      "one" |> install!() |> set(access_token_expires_at: from_now(-10))
      count = slow_shopify()

      first = in_task(fn -> Tokens.fresh(TestApp, @shop) end)
      assert_receive {:waiting, shopify}, 5_000
      second = in_task(fn -> Tokens.fresh(TestApp, @shop) end)
      refute Task.yield(second, 300)
      send(shopify, :answer)

      assert Task.await(first) == {:ok, "shpat_access_of_number_1"}
      assert Task.await(second) == {:ok, "shpat_access_of_number_1"}
      assert Agent.get(count, & &1) == 1
    end

    test "an install during a renewal waits, and the last keys issued are the ones kept" do
      "one"
      |> install!()
      |> set(refresh_token_expires_at: from_now(3600), access_token_expires_at: from_now(-10))

      slow_shopify()

      renewal = in_task(fn -> Tokens.fresh(TestApp, @shop) end)
      assert_receive {:waiting, shopify}, 5_000

      # A sign-in of the app's own always asks Shopify for new keys.
      sign_in =
        in_task(fn ->
          AshStoreroom.store_tokens(TestApp, @shop, fn -> {:ok, keys_answer("sign_in")} end)
        end)

      install = in_task(fn -> AshStoreroom.install(TestApp, id_token()) end)
      refute Task.yield(sign_in, 300)
      refute Task.yield(install, 0)
      send(shopify, :answer)

      assert {:ok, "shpat_access_of_number_1"} = Task.await(renewal)
      assert {:ok, _} = Task.await(sign_in)
      assert {:ok, _} = Task.await(install)
      assert %{access_token: "shpat_access_of_sign_in"} = row()
      assert row().refresh_token == "shprt_refresh_of_sign_in"
    end

    test "two sign-ins at once make one exchange" do
      count = slow_shopify()
      first = in_task(fn -> AshStoreroom.install(TestApp, id_token()) end)
      assert_receive {:waiting, shopify}, 5_000
      second = in_task(fn -> AshStoreroom.install(TestApp, id_token()) end)
      refute Task.yield(second, 300)
      send(shopify, :answer)

      assert {:ok, %{id: id}} = Task.await(first)
      assert {:ok, %{id: ^id}} = Task.await(second)
      assert Agent.get(count, & &1) == 1
    end

    test "an uninstall during a sign-in waits, and one from before it changes nothing" do
      "one" |> install!() |> set(needs_reopen_at: DateTime.utc_now())
      slow_shopify()

      sign_in = in_task(fn -> AshStoreroom.install(TestApp, id_token()) end)
      assert_receive {:waiting, shopify}, 5_000
      # Shopify sent this while the sign-in ran, so it is about this install.
      at = DateTime.utc_now()
      uninstall = in_task(fn -> AshStoreroom.uninstall(TestApp, @shop, at) end)
      refute Task.yield(uninstall, 300)
      send(shopify, :answer)

      assert {:ok, %{status: :active}} = Task.await(sign_in)
      assert {:ok, %{status: :uninstalled}} = Task.await(uninstall)
      assert row().access_token == nil
    end

    test "a process that waits holds no transaction open" do
      test = self()

      holder =
        in_task(fn ->
          AshStoreroom.Lock.run(TestApp, @shop, fn ->
            send(test, :held)
            assert_receive :let_go, 20_000
            {:done, :ok}
          end)
        end)

      assert_receive :held, 5_000

      waiters =
        for _ <- 1..3 do
          in_task(fn -> AshStoreroom.Lock.run(TestApp, @shop, fn -> {:done, :ok} end) end)
        end

      # A waiter's own try is a short transaction, so one count may see it.
      open =
        for _ <- 1..30 do
          Process.sleep(20)

          %{rows: [[open]]} =
            TestRepo.query!(
              "SELECT count(*) FROM pg_stat_activity " <>
                "WHERE datname = current_database() AND state = 'idle in transaction'"
            )

          open
        end

      assert Enum.min(open) == 1
      send(holder.pid, :let_go)
      for task <- [holder | waiters], do: assert(:ok = Task.await(task))
    end

    test "a crash after Shopify answered and before the save is repaired by the next renewal" do
      "one" |> install!() |> set(access_token_expires_at: from_now(-10))
      test = self()

      # The old refresh token works until the app uses the new one.
      shopify(fn conn, params ->
        send(test, {:refreshed_with, params["refresh_token"], self()})
        Req.Test.json(conn, keys_answer("lost"))
      end)

      {pid, ref} =
        spawn_monitor(fn ->
          :ok = Sandbox.checkout(TestRepo, sandbox: false)
          Req.Test.allow(TestApp, test, self())

          AshStoreroom.Lock.run(TestApp, @shop, fn ->
            {:ok, _} = AshStoreroom.TokenExchange.refresh(TestApp, @shop, "shprt_refresh_of_one")
            exit(:shutdown)
          end)
        end)

      assert_receive {:DOWN, ^ref, :process, ^pid, :shutdown}, 5_000
      assert row().refresh_token == "shprt_refresh_of_one"

      shopify("two")
      assert {:ok, "shpat_access_of_two"} = Tokens.fresh(TestApp, @shop)
      assert_received {:token_request, _, %{"refresh_token" => "shprt_refresh_of_one"}}
    end

    test "a process that cannot get the lock says so" do
      "one" |> install!() |> set(access_token_expires_at: from_now(-10))
      test = self()

      holder =
        in_task(fn ->
          AshStoreroom.Lock.run(TestApp, @shop, fn ->
            send(test, :held)
            assert_receive :let_go, 20_000
            {:done, :ok}
          end)
        end)

      assert_receive :held, 5_000
      # Another store and another app are free.
      assert :free =
               AshStoreroom.Lock.run(TestApp, "hats.myshopify.com", fn -> {:done, :free} end)

      assert :free = AshStoreroom.Lock.run(OtherTestApp, @shop, fn -> {:done, :free} end)

      assert {:error, %Error{reason: :busy}} = Tokens.fresh(TestApp, @shop)
      send(holder.pid, :let_go)
      assert :ok = Task.await(holder)
    end
  end
end
