defmodule AbsintheHelpers.Directives.SemanticNonNullTest do
  use ExUnit.Case, async: true

  alias AbsintheHelpers.Phases.ApplyConstraints

  defmodule Schema do
    use Absinthe.Schema

    @prototype_schema AbsintheHelpers.Directives.Constraints

    directive :semantic_non_null do
      arg(:levels, list_of(:integer), default_value: [0])
      on([:field_definition])
    end

    query do
      field :order, :string, directives: [:semantic_non_null] do
        resolve(fn _, _ -> {:ok, "order"} end)
      end

      field :tags, list_of(:string), directives: [semantic_non_null: [levels: [0, 1]]] do
        resolve(fn _, _ -> {:ok, ["tag"]} end)
      end

      field :name, :string do
        arg(:value, :string, directives: [constraints: [min: 3]])

        resolve(fn %{value: value}, _ -> {:ok, value} end)
      end
    end
  end

  test "renders the directive's definition and the fields that apply it in SDL" do
    sdl = Absinthe.Schema.to_sdl(Schema)

    assert sdl =~ ~r/directive @semanticNonNull\(levels: \[Int\]( = \[0\])?\) on FIELD_DEFINITION/
    assert sdl =~ "order: String @semanticNonNull"
    assert sdl =~ "tags: [String] @semanticNonNull(levels: [0, 1])"
  end

  test "leaves execution unchanged" do
    assert {:ok, %{data: %{"order" => "order", "tags" => ["tag"]}}} =
             Absinthe.run("{ order tags }", Schema)
  end

  test "keeps @constraints working in the same prototype" do
    assert {:ok, %{errors: [_]}} =
             Absinthe.run(~s|{ name(value: "ab") }|, Schema,
               pipeline_modifier: &ApplyConstraints.add_to_pipeline/2
             )
  end
end
