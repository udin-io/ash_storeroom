defmodule AshStoreroom.Webhooks.Shape do
  @moduledoc false
  # Shopify signs a webhook's body and not its topic. Someone who holds one
  # signed body could send it again under another topic, so this compares the
  # body with the topic. The field names come from shopify.dev's webhook
  # reference; `test/fixtures/webhook_fields.json` lists them for every topic.

  alias AshStoreroom.Domain

  @privacy_topics ["customers/data_request", "customers/redact", "shop/redact"]

  # What only the other privacy topics hold, besides `customer`.
  @foreign %{
    "customers/data_request" => ["orders_to_redact"],
    "customers/redact" => ["orders_requested", "data_request"],
    "shop/redact" => ["orders_requested", "orders_to_redact", "data_request"]
  }

  # Topics about something that is gone, whose body is smaller than the body of
  # the thing itself. `id` and `admin_graphql_api_id` are fine in all of them.
  # Topics that send the whole thing, such as `companies/delete`, cannot be
  # told from an update.
  @small %{
    "channels/delete" => [],
    "checkouts/delete" => [],
    "collection_publications/delete" => [],
    "collections/delete" => ["published_scope"],
    "customer_groups/delete" => [],
    "customers/delete" => ["tax_exemptions"],
    "discounts/delete" => ["deleted_at"],
    "draft_orders/delete" => [],
    "inventory_items/delete" => [
      "country_code_of_origin",
      "province_code_of_origin",
      "harmonized_system_code",
      "country_harmonized_system_codes"
    ],
    "inventory_levels/disconnect" => ["inventory_item_id", "location_id"],
    "inventory_shipments/delete" => ["inventory_transfer_id", "happened_at"],
    "locations/delete" => [],
    "markets/delete" => [],
    "metafield_definitions/delete" => ["type", "created_by_app_id"],
    "metaobjects/delete" => ["type", "handle", "created_by_app_id"],
    "orders/delete" => [],
    "payment_terms/delete" => [],
    "product_publications/delete" => ["product_id", "publication_id"],
    "products/delete" => [],
    "rollouts/delete" => ["deleted_at"],
    "segments/delete" => [],
    "selling_plan_groups/delete" => [],
    "themes/delete" => []
  }

  # The same, for bodies that wrap the thing.
  @small_inside %{
    "collection_listings/remove" => {"collection_listing", "collection_id"},
    "product_listings/remove" => {"product_listing", "product_id"},
    "scheduled_product_listings/remove" => {"scheduled_product_listing", "product_id"}
  }

  def privacy_topics, do: @privacy_topics

  @doc false
  def small_topics, do: Map.keys(@small)

  @doc """
  Returns whether the body itself names the store, or `:error` when the body
  does not fit the topic or names another store.
  """
  def check(topic, shop, body) do
    named = for key <- ["shop_domain", "myshopify_domain"], Map.has_key?(body, key), do: body[key]

    cond do
      Enum.any?(named, &(Domain.normalize(&1) != {:ok, shop})) -> :error
      not fits?(topic, body) -> :error
      true -> {:ok, named != []}
    end
  end

  # These four must name the store. An uninstall names it as `myshopify_domain`
  # and a privacy topic as `shop_domain`, so neither passes for the other.
  defp fits?("app/uninstalled", body), do: Map.has_key?(body, "myshopify_domain")

  defp fits?(topic, body) when is_map_key(@foreign, topic) do
    Map.has_key?(body, "shop_domain") and
      Map.has_key?(body, "customer") == String.starts_with?(topic, "customers/") and
      not Enum.any?(@foreign[topic], &Map.has_key?(body, &1))
  end

  defp fits?(topic, body) when is_map_key(@small, topic),
    do: Map.keys(body) -- ["id", "admin_graphql_api_id" | @small[topic]] == []

  defp fits?(topic, body) when is_map_key(@small_inside, topic) do
    {wrapper, id} = @small_inside[topic]
    match?(%{^wrapper => %{^id => _} = inside} when map_size(inside) == 1, body)
  end

  defp fits?(_topic, _body), do: true
end
