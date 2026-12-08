# Absinthe Helpers

This package provides three key features:

1. **constraints**: enforce validation rules (like `min`, `max`, etc.) on fields and arguments in your schema
2. **transforms**: apply custom transformations (like `Trim`, `ToInteger`, etc.) to input fields and arguments
3. **error formatting**: GraphQL specification compliant error formatting for validation and transform failures

## Installation

Add `absinthe_helpers` to your list of dependencies in `mix.exs`:

```elixir
def deps do
  [
    {:absinthe_helpers, "~> 0.4"}
  ]
end
```

Then, run:

```bash
mix deps.get
```

### Setup: adding constraints, transforms, and error formatting to your Absinthe pipeline

Follow these steps:

1. Add constraints, transforms, and error formatting to your Absinthe pipeline:

```elixir
forward "/graphql",
    to: Absinthe.Plug,
    init_opts: [
      schema: MyProject.Schema,
      pipeline: {__MODULE__, :absinthe_pipeline},
    ]

def absinthe_pipeline(config, opts) do
  config
  |> Absinthe.Plug.default_pipeline(opts)
  |> AbsintheHelpers.Phases.ApplyConstraints.add_to_pipeline(opts)
  |> AbsintheHelpers.Phases.ApplyTransforms.add_to_pipeline(opts)
  |> AbsintheHelpers.Phases.ApplyErrorFormatting.add_to_pipeline(opts)
end
```

2. Add constraints to your schema:

```elixir
defmodule MyApp.Schema do
  use Absinthe.Schema
  @prototype_schema AbsintheHelpers.Directives.Constraints

  directive :constraints do
    on([:argument_definition, :field_definition, :input_field_definition])

    arg(:min, :integer, description: "Minimum value allowed")
    arg(:max, :integer, description: "Maximum value allowed")
    arg(:min_items, :integer, description: "Minimum number of items allowed in a list")
    arg(:max_items, :integer, description: "Maximum number of items allowed in a list")
    arg(:regex, :string, description: "Pattern to match for a string")
  end

  query do
  end

  mutation do
  end

  # ...
end
```

---

## Constraints

The `constraints` directive allows you to enforce validation rules on fields and arguments in your GraphQL schema. Constraints are applied at the schema level and are visible in the GraphQL schema, making them accessible to the frontend.

### Example: graphql schema with constraints

```graphql
"Overrides for location-specific service pricing."
input LocationOverrideInput {
  duration: Int @constraints(min: 300, max: 43200)
  price: Decimal @constraints(min: 0, max: 100000000)
  priceType: ServicePriceType
  locationId: ID!
}
```

### How to use constraints

1. Apply constraints to a field or argument:

```elixir
field :my_list, list_of(:integer) do
  directive(:constraints, [min_items: 2, max_items: 5, min: 1, max: 100])

  resolve(&MyResolver.resolve/3)
end

field :my_field, :integer do
  arg :my_arg, non_null(:string), directives: [constraints: [min: 10, regex: "^[a-zA-Z]+$"]]

  resolve(&MyResolver.resolve/3)
end
```

---

## Semantic non-null

The `semanticNonNull` directive marks a nullable field as one that is only null when an error occurred, as proposed by the GraphQL Nullability Working Group. The field stays nullable, so an error nulls only that field instead of its parent, and clients that understand the directive (Relay, Apollo Kotlin, GraphQL Code Generator) can treat it as non-null.

The definition is the one Relay and graphql-sock use:

```graphql
directive @semanticNonNull(levels: [Int] = [0]) on FIELD_DEFINITION
```

`levels` lists the semantically non-null positions: `0` is the field itself, `1` the items of a list, and so on.

### How to use semantic non-null

1. Use `AbsintheHelpers.Directives.Constraints` as the prototype schema. It holds both directives, because a schema has one prototype schema.

2. Declare the directive in your schema, so the SDL Absinthe renders defines it as well as applying it:

```elixir
directive :semantic_non_null do
  arg(:levels, list_of(:integer), default_value: [0])
  on([:field_definition])
end
```

3. Apply it to fields:

```elixir
field :order, :order, directives: [:semantic_non_null]

field :tags, list_of(:string) do
  directive(:semantic_non_null, levels: [0, 1])

  resolve(&MyResolver.resolve/3)
end
```

4. Enforce it from your schema's `middleware/3`. A field that applies the directive and resolves to `nil` without an error then gets an `INTERNAL_SERVER_ERROR` error, "Cannot return null for semantically non-nullable field.", at its path, so its `null` always comes with an error. Only level 0, the field's own value, is enforced.

```elixir
def middleware(middleware, field, _object) do
  AbsintheHelpers.Middleware.SemanticNonNull.add(middleware, field)
end
```

The rendered SDL then reads:

```graphql
order: Order @semanticNonNull
tags: [String] @semanticNonNull(levels: [0, 1])
```

A schema that applies the directive to a position that is already non-null, such as `non_null(:string)`, or to a level that is not a list position, does not compile.

---

## Transforms

Transforms allow you to modify or coerce input values at runtime. You can apply these transformations to individual fields, lists, or arguments in your Absinthe schema.

### Example: applying transforms in your schema

1. Apply transforms directly to a field:

```elixir
alias AbsintheHelpers.Transforms.ToInteger
alias AbsintheHelpers.Transforms.Trim
alias AbsintheHelpers.Transforms.Increment

field :employee_id, :id do
  meta transforms: [Trim, ToInteger, {Increment, 3}]
end
```

2. Apply transforms to a list of values:

```elixir
field :employee_ids, non_null(list_of(non_null(:id))) do
  meta transforms: [Trim, ToInteger, {Increment, 3}]
end
```

3. Apply transforms to an argument:

```elixir
field(:create_booking, :string) do
  arg(:employee_id, non_null(:id),
    __private__: [meta: [transforms: [Trim, ToInteger, {Increment, 3}]]]
  )

  resolve(&TestResolver.run/3)
end
```

## Error Formatting

The package includes GraphQL specification compliant error formatting. When enabled, validation errors from constraints or transform failures are formatted consistently.

For multiple related errors, they are grouped under a single error with BAD_USER_INPUT code. Each field's `path` starts from the argument name and includes list indexes, and `reason` is the failure in SCREAMING_SNAKE_CASE:

```json
{
  "errors": [
    {
      "message": "Invalid input",
      "extensions": {
        "code": "BAD_USER_INPUT",
        "details": {
          "fields": [
            {
              "message": "min_not_met",
              "path": ["input", "description"],
              "reason": "MIN_NOT_MET",
              "details": {
                "min": 5
              },
              "locations": [
                {
                  "line": 6,
                  "column": 7
                }
              ],
              "custom_error_code": "min_not_met"
            },
            {
              "message": "max_exceeded",
              "path": ["input", "lineItems", 1, "quantity"],
              "reason": "MAX_EXCEEDED",
              "details": {
                "max": 10
              },
              "locations": [
                {
                  "line": 7,
                  "column": 7
                }
              ],
              "custom_error_code": "max_exceeded"
            }
          ]
        }
      },
      "locations": []
    }
  ]
}
```

`custom_error_code` is deprecated in favour of `reason` and will be removed in a later release.

Without `ApplyErrorFormatting` in the pipeline, constraint and transform failures reach the client with `code`, `group_code` and `path` on the error itself and no `extensions`, which no GraphQL client expects. Add it whenever you add `ApplyConstraints` or `ApplyTransforms`.

### Upgrading from 0.2

0.3 changes the `path` of constraint and transform failures, formatted or not. In 0.2 it was only the name of the failing argument or input field, `["description"]`. It is now the path from the argument, with list indexes: `["service", "description"]`, `["service", "override_ids", 1]`. A top-level scalar argument keeps the path it had. Anything that finds a field by this `path`, such as a client form or a pipeline phase that rewrites these errors, has to match the full path.
