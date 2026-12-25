defmodule AshStoreroom.Webhooks.Dsl do
  @moduledoc false

  alias AshStoreroom.Webhooks.Route

  @target [
    resource: [type: :atom, required: true, doc: "The resource that has the action."],
    action: [type: :atom, required: true, doc: "A create action or a generic action."]
  ]

  @kept [
    fields: [
      type: {:list, :string},
      default: [],
      doc: """
      The fields of the body the action gets, such as `"id"` or `"line_items.sku"`. A field that \
      holds an object or a list comes whole. The library drops every other field before it saves \
      the job.
      """
    ],
    transform: [
      type: {:mfa_or_fun, 1},
      doc: """
      Changes the kept fields before the library saves the job, for example to hash an email. It \
      gets a map and returns one.
      """
    ]
  ]

  @on %Spark.Dsl.Entity{
    name: :on,
    describe: "Runs an action for each webhook of a topic.",
    examples: [
      """
      on "products/update", MyApp.Catalog.Product, :sync, fields: ["id", "title", "variants.sku"]
      """
    ],
    target: Route,
    args: [:topic, :resource, :action],
    auto_set_fields: [privacy?: false],
    schema:
      [topic: [type: :string, required: true, doc: "The topic, as Shopify writes it."]] ++
        @target ++ @kept
  }

  @privacy %Spark.Dsl.Entity{
    name: :privacy,
    describe: "Runs an action for one of Shopify's three privacy topics. Each one is required.",
    examples: [
      """
      privacy "shop/redact", MyApp.Privacy.Request, :erase_store
      """
    ],
    target: Route,
    args: [:topic, :resource, :action],
    auto_set_fields: [privacy?: true],
    schema:
      [
        topic: [
          type: {:one_of, AshStoreroom.Webhooks.Shape.privacy_topics()},
          required: true,
          doc: "`customers/data_request`, `customers/redact` or `shop/redact`."
        ]
      ] ++ @target ++ @kept
  }

  @webhooks %Spark.Dsl.Section{
    name: :webhooks,
    describe: "Which action runs for each of Shopify's webhook topics.",
    schema: [
      app: [
        type: :atom,
        required: true,
        doc: "The module that uses `AshStoreroom.App`."
      ],
      delivery: [
        type: :atom,
        required: true,
        doc: "The resource that uses `AshStoreroom.Webhooks.Delivery`."
      ]
    ],
    entities: [@on, @privacy]
  }

  use Spark.Dsl.Extension,
    sections: [@webhooks],
    transformers: [AshStoreroom.Webhooks.Transformers.CheckTopics],
    verifiers: [AshStoreroom.Webhooks.Verifiers.CheckActions]
end
