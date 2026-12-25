defmodule AshStoreroom.Client do
  @moduledoc false
  # Every request to a store goes through here.

  alias AshStoreroom.{App, Connection, Domain, Error}

  require Logger

  @default_max_wait 60_000
  # The shortest wait doubles with each try, so a throttled answer that asks
  # for no wait never starts a burst of calls.
  @first_wait 100
  @longest_first_wait 5_000

  # `receive_timeout` restarts with each piece of the answer, so
  # `request_timeout` holds the total.
  @connect_timeout 5_000
  @request_timeout 30_000
  @timeouts [receive_timeout: 15_000, request_timeout: @request_timeout]

  @doc "Sends one GraphQL document and returns the answer's data."
  def query(%Connection{} = connection, query, opts) do
    opts = Keyword.validate!(opts, variables: %{}, throttle: :wait, max_wait: @default_max_wait)

    unless opts[:throttle] in [:wait, :fail_fast] and is_integer(opts[:max_wait]) do
      raise ArgumentError,
            ":throttle is :wait or :fail_fast, and :max_wait is a number of milliseconds"
    end

    check_key!(connection.access_token)

    run(%{
      connection: connection,
      json: %{query: query, variables: opts[:variables]},
      wait?: opts[:throttle] == :wait,
      deadline: now() + opts[:max_wait],
      shortest_wait: @first_wait
    })
  end

  # A fixed message, because the value may hold the key in another shape.
  defp check_key!(key) when is_binary(key) and key != "", do: :ok
  defp check_key!(_key), do: raise(ArgumentError, "a store's access token must be a string")

  defp run(call) do
    case send_query(call) do
      {:ok, body} -> read_answer(call, body)
      {:throttled, ms} -> wait_and_retry(call, ms)
      error -> error
    end
  end

  defp read_answer(call, %{"errors" => errors} = body) when errors not in [nil, []] do
    if throttled?(errors),
      do: wait_and_retry(call, wait_ms(body)),
      else: failed(call.connection, :graphql, codes: codes(errors))
  end

  defp read_answer(_call, %{"data" => %{} = data}), do: {:ok, data}
  defp read_answer(call, _body), do: failed(call.connection, :bad_response)

  defp wait_and_retry(call, ms) do
    ms = max(ms, call.shortest_wait)

    if call.wait? and now() + ms < call.deadline do
      Logger.info("Shopify throttled #{call.connection.shop}; trying again in #{ms} ms")
      Process.sleep(ms)
      run(%{call | shortest_wait: min(call.shortest_wait * 2, @longest_first_wait)})
    else
      failed(call.connection, :throttled)
    end
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp throttled?(errors) do
    is_list(errors) and
      Enum.any?(errors, &match?(%{"extensions" => %{"code" => "THROTTLED"}}, &1))
  end

  # The points this query is short of, at the rate the store gets them back.
  defp wait_ms(%{"extensions" => %{"cost" => cost}}) do
    with %{"requestedQueryCost" => wanted, "throttleStatus" => status} <- cost,
         %{"currentlyAvailable" => available, "restoreRate" => rate} <- status,
         true <- is_number(wanted) and is_number(available) and is_number(rate) and rate > 0 do
      ceil(max(wanted - available, 0) / rate * 1_000)
    else
      _ -> 1_000
    end
  end

  defp wait_ms(_body), do: 1_000

  # Codes only, because a message can quote the store's data. A code that does
  # not look like one is not Shopify's.
  defp codes(errors) do
    for error <- List.wrap(errors) do
      with %{"extensions" => %{"code" => code}} when is_binary(code) <- error,
           true <- Regex.match?(~r/\A[A-Z][A-Z_]{1,59}\z/, code) do
        code
      else
        _ -> "UNKNOWN"
      end
    end
  end

  defp send_query(%{connection: connection, json: json} = call) do
    settings = App.settings!(connection.app)
    path = "/admin/api/#{settings.api_version}/graphql.json"

    options = [
      json: json,
      headers: [{"x-shopify-access-token", connection.access_token}],
      request_timeout: call.deadline |> Kernel.-(now()) |> max(1) |> min(@request_timeout)
    ]

    with {:ok, response} <- post(settings, connection.shop, path, options) do
      check_version(settings, response)

      case response do
        %{status: 200, body: body} -> decode(connection, body)
        # Shopify's rate limit guide recommends one second after a 429.
        %{status: 429} -> {:throttled, retry_after_ms(response)}
        %{status: 401} -> failed(connection, :unauthorized, status: 401)
        %{status: 403} -> failed(connection, :forbidden, status: 403)
        %{status: status} -> failed(connection, :http, status: status)
      end
    end
  end

  @doc "Reads a JSON object from an answer's raw body."
  def decode(store, body) do
    case JSON.decode(body) do
      {:ok, %{} = object} -> {:ok, object}
      _ -> failed(store, :bad_response)
    end
  end

  @doc """
  Posts to `path` on the store and returns the answer with its raw body. The app's `req_options` come first, so they
  cannot change the address or turn redirects on. A redirect could send the
  store's key or the client secret to another host.

  The body stays raw because an error page is not always JSON, and its status
  matters more than its text.
  """
  def post(settings, shop, path, options) do
    with {:ok, shop} <- Domain.normalize(shop) do
      @timeouts
      |> Keyword.merge(settings.req_options)
      |> Keyword.merge(options)
      |> Keyword.update(:connect_options, [timeout: @connect_timeout], fn connect_options ->
        Keyword.put_new(connect_options, :timeout, @connect_timeout)
      end)
      |> Keyword.merge(
        url: "https://#{shop}#{path}",
        decode_body: false,
        redirect: false,
        retry: false
      )
      |> Req.post()
      |> case do
        {:ok, response} -> {:ok, response}
        {:error, exception} -> failed(%{shop: shop}, :transport, [], kind(exception))
      end
    end
  end

  # The kind only: a message can quote a header or the answer's body.
  defp kind(%{__struct__: struct, reason: reason}) when is_atom(reason),
    do: "#{inspect(struct)} #{inspect(reason)}"

  defp kind(%{__struct__: struct}), do: inspect(struct)

  @doc "Logs a failed call and returns its error."
  def failed(%{shop: shop}, reason, fields \\ [], note \\ nil) do
    error = struct!(%Error{reason: reason, shop: shop}, fields)

    Logger.warning(fn ->
      "#{Exception.message(error)}#{if note, do: ": " <> note}"
    end)

    {:error, error}
  end

  defp retry_after_ms(response) do
    with [value | _] <- Req.Response.get_header(response, "retry-after"),
         {seconds, ""} <- Float.parse(value) do
      ceil(seconds * 1_000)
    else
      _ -> 1_000
    end
  end

  # Shopify answers with the oldest version it still supports when the one we
  # asked for is gone, so a field can change with no error.
  defp check_version(settings, response) do
    asked = settings.api_version

    case Req.Response.get_header(response, "x-shopify-api-version") do
      [got | _] when got != asked -> log_version_once(settings.app, asked, got)
      _ -> :ok
    end
  end

  defp log_version_once(app, asked, got) do
    key = {__MODULE__, :version, app, asked}

    unless :persistent_term.get(key, nil) do
      :persistent_term.put(key, true)

      Logger.warning(
        "#{inspect(app)} asks for Shopify's API version #{asked}, " <>
          "and Shopify answers with version #{inspect(got)}. Update `api_version`."
      )
    end

    :ok
  end

  @doc "Walks a connection's pages. See `AshStoreroom.each_page/5`."
  def each_page(connection, query, path, fun, opts) do
    walk(connection, query, path, fun, opts, [nil], [])
  end

  defp walk(connection, query, path, fun, opts, [cursor | _] = cursors, acc) do
    variables = opts |> Keyword.get(:variables, %{}) |> Map.new() |> put_cursor(cursor)

    with {:ok, data} <-
           AshStoreroom.query(connection, query, Keyword.put(opts, :variables, variables)),
         {:ok, nodes, next} <- read_page(data, path),
         false <- next in cursors and next != nil,
         {:ok, items} <- fun.(nodes) do
      acc = Enum.reverse(items, acc)

      if next,
        do: walk(connection, query, path, fun, opts, [next | cursors], acc),
        else: {:ok, Enum.reverse(acc)}
    else
      # `true` is a cursor we already followed: the walk would never end.
      bad when bad in [:bad_page, true] ->
        failed(connection, :bad_response, [], "a page of #{Enum.join(path, ".")}")

      error ->
        error
    end
  end

  defp put_cursor(variables, cursor), do: Map.put(variables, "cursor", cursor)

  # Only a page that says it is the last ends the walk. Anything else is a
  # part of the list, and a caller that deletes what is missing from the list
  # would delete too much.
  defp read_page(data, path) do
    case get_in(data, path) do
      %{"nodes" => nodes, "pageInfo" => %{"hasNextPage" => false}} when is_list(nodes) ->
        {:ok, nodes, nil}

      %{"nodes" => nodes, "pageInfo" => %{"hasNextPage" => true, "endCursor" => next}}
      when is_list(nodes) and is_binary(next) ->
        {:ok, nodes, next}

      _ ->
        :bad_page
    end
  end
end
