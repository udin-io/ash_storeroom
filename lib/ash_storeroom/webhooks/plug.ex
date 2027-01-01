defmodule AshStoreroom.Webhooks.Plug do
  @moduledoc """
  Receives Shopify's webhooks. Put it in your endpoint **before**
  `Plug.Parsers`, because Shopify signs the raw body:

      plug AshStoreroom.Webhooks.Plug,
        webhooks: MyApp.Webhooks,
        at: "/webhooks/shopify"

      plug Plug.Parsers, ...

  Every other path passes through. Use the address for all your topics, the
  three privacy topics included.

  ## What it answers

    * 200 - the webhook is saved, was saved before, or has a topic you do not
      list. The action runs in a job, so Shopify gets its answer within its 5
      seconds.
    * 401 - the signature is wrong, the body does not start with `{` or is not
      a JSON object, it names another store than the header, or it does not fit
      the topic
    * 400 - a header is missing
    * 405, 413 - not a POST, or a body over `:max_bytes`
    * 500 - the app has no client secret, or `Plug.Parsers` read the body first

  ## Options

    * `:webhooks` - your `AshStoreroom.Webhooks` module
    * `:at` - the path
    * `:max_bytes` - the largest body it reads. The default is 2,000,000.
  """

  @behaviour Plug

  import Plug.Conn

  alias Ash.Error.Changes.StaleRecord
  alias AshStoreroom.{App, Domain, Error, Failure, Hmac}
  alias AshStoreroom.Store.Internal
  alias AshStoreroom.Webhooks.{Fields, Info, Shape, Worker}

  require Logger

  @impl Plug
  def init(opts) do
    opts = Keyword.validate!(opts, [:webhooks, :at, max_bytes: 2_000_000])

    %{
      webhooks: Keyword.fetch!(opts, :webhooks),
      path: opts |> Keyword.fetch!(:at) |> String.split("/", trim: true),
      max_bytes: opts[:max_bytes]
    }
  end

  @impl Plug
  def call(%Plug.Conn{path_info: path} = conn, %{path: path} = opts) do
    app = Info.webhooks_app!(opts.webhooks)

    with :ok <- check_method(conn),
         :ok <- check_unread(conn),
         {:ok, raw, conn} <- read(conn, opts.max_bytes),
         :ok <- check_signature(app, conn, raw),
         {:ok, body} <- decode(raw),
         {:ok, webhook} <- read_headers(conn),
         {:ok, webhook} <- match_body(webhook, body) do
      save(app, opts.webhooks, webhook, body)
      answer(conn, 200, "")
    else
      {status, message} -> answer(conn, status, message)
    end
  end

  def call(conn, _opts), do: conn

  defp answer(conn, status, message) do
    conn |> put_resp_content_type("text/plain") |> send_resp(status, message) |> halt()
  end

  defp check_method(%{method: "POST"}), do: :ok
  defp check_method(_conn), do: {405, "POST only"}

  defp check_unread(%{body_params: %Plug.Conn.Unfetched{}}), do: :ok

  defp check_unread(_conn) do
    Logger.error("Put AshStoreroom.Webhooks.Plug before Plug.Parsers in the endpoint")
    {500, ""}
  end

  defp read(conn, max_bytes) do
    case read_body(conn, length: max_bytes) do
      {:ok, raw, conn} -> {:ok, raw, conn}
      {:error, _reason} -> {400, "the body did not arrive"}
      {:more, _part, _conn} -> {413, "the body is too large"}
    end
  end

  defp check_signature(app, conn, raw) do
    case Hmac.verify(app, raw, header(conn, "x-shopify-hmac-sha256")) do
      :ok ->
        :ok

      {:error, %Error{reason: :invalid_signature}} ->
        {401, "wrong signature"}

      {:error, error} ->
        Logger.error("#{inspect(app)} refuses every webhook: #{Exception.message(error)}")
        {500, ""}
    end
  end

  # Shopify's "Verify webhook deliveries" page asks for a body that starts with
  # `{`, with no space before it. `JSON.decode/1` takes one with a space.
  defp decode(raw) do
    with "{" <> _ <- raw,
         {:ok, %{} = body} <- JSON.decode(raw) do
      {:ok, body}
    else
      _ -> {401, "the body is not a JSON object"}
    end
  end

  defp read_headers(conn) do
    with topic when is_binary(topic) <- header(conn, "x-shopify-topic"),
         id when is_binary(id) <- header(conn, "x-shopify-webhook-id"),
         {:ok, shop} <- Domain.normalize(header(conn, "x-shopify-shop-domain")) do
      {:ok, %{id: id, topic: topic, shop: shop, triggered_at: triggered_at(conn)}}
    else
      _ -> {400, "a header is missing"}
    end
  end

  # A missing time, or one that does not parse, reads as unknown, and the
  # action runs.
  defp triggered_at(conn) do
    with value when is_binary(value) <- header(conn, "x-shopify-triggered-at"),
         {:ok, at, _offset} <- DateTime.from_iso8601(value) do
      at
    else
      _ -> nil
    end
  end

  defp header(conn, name) do
    case get_req_header(conn, name) do
      [value] when value != "" and byte_size(value) <= 255 -> value
      _ -> nil
    end
  end

  defp match_body(webhook, body) do
    case Shape.check(webhook.topic, webhook.shop, body) do
      {:ok, named?} ->
        {:ok, Map.put(webhook, :store_in_body?, named?)}

      :error ->
        Logger.warning(
          "Refused a webhook from #{webhook.shop}: its body does not fit #{inspect(webhook.topic)}"
        )

        {401, "the body does not fit the headers"}
    end
  end

  defp save(app, webhooks, webhook, body) do
    case {Info.route(webhooks, webhook.topic), webhook.topic} do
      {nil, "app/uninstalled"} -> insert(app, webhooks, webhook, %{})
      {nil, topic} -> Logger.info("No action for the webhook topic #{inspect(topic)}")
      {route, _topic} -> insert(app, webhooks, webhook, keep(route, body))
    end
  end

  defp keep(%{transform: nil} = route, body), do: Fields.take(body, route.fields)

  defp keep(route, body) do
    payload = Fields.take(body, route.fields)

    case Failure.catch_raise(fn -> transform(route.transform, payload) end) do
      %{} = payload -> payload
      {:error, error} -> raise "the transform for #{route.topic}: #{Failure.describe(error)}"
      _other -> raise "the transform for #{route.topic} did not return a map"
    end
  end

  defp transform({module, function, args}, payload), do: apply(module, function, [payload | args])
  defp transform(transform, payload), do: transform.(payload)

  defp insert(app, webhooks, webhook, payload) do
    settings = App.settings!(app)
    delivery = Info.webhooks_delivery!(webhooks)
    check_repo!(settings.oban, delivery)

    job =
      Worker.new(
        %{
          webhooks: inspect(webhooks),
          topic: webhook.topic,
          shop_domain: webhook.shop,
          triggered_at: webhook.triggered_at,
          store_in_body: webhook.store_in_body?,
          payload: Fields.without_nul(payload)
        },
        queue: settings.queue
      )

    attrs = %{
      webhook_id: webhook.id,
      topic: webhook.topic,
      shop_domain: webhook.shop,
      triggered_at: webhook.triggered_at
    }

    delivery
    |> Ash.Changeset.for_create(:record, attrs,
      authorize?: true,
      context: Internal.context(app: app, shop_domain: webhook.shop, job: {settings.oban, job})
    )
    |> Ash.create()
    |> case do
      {:ok, _delivery} -> :ok
      {:error, error} -> unless repeated?(error), do: raise(error)
    end
  end

  defp repeated?(%{errors: errors}), do: Enum.any?(errors, &is_struct(&1, StaleRecord))

  # Two repos would mean two transactions, and a crash between them would lose
  # the job of a webhook we said we have.
  defp check_repo!(oban, delivery) do
    repo = AshPostgres.DataLayer.Info.repo(delivery, :mutate)

    unless Oban.config(oban).repo == repo do
      raise ArgumentError, "#{inspect(delivery)} needs the repo that Oban uses"
    end
  end
end
