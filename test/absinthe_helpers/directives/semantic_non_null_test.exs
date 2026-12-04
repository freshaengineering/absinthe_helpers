defmodule AbsintheHelpers.Directives.SemanticNonNullTest do
  use ExUnit.Case, async: true

  alias AbsintheHelpers.Phases.ApplyConstraints

  defmodule Schema do
    use Absinthe.Schema

    alias AbsintheHelpers.Middleware.SemanticNonNull

    @prototype_schema AbsintheHelpers.Directives.Constraints

    directive :semantic_non_null do
      arg(:levels, list_of(:integer), default_value: [0])
      on([:field_definition])
    end

    def middleware(middleware, field, _object), do: SemanticNonNull.add(middleware, field)

    object :profile do
      field(:handle, :string, directives: [:semantic_non_null])
    end

    query do
      field :order, :string, directives: [:semantic_non_null] do
        resolve(fn _, _ -> {:ok, "order"} end)
      end

      field :tags, list_of(:string), directives: [semantic_non_null: [levels: [0, 1]]] do
        resolve(fn _, _ -> {:ok, ["tag"]} end)
      end

      field :missing_order, :string, directives: [:semantic_non_null] do
        resolve(fn _, _ -> {:ok, nil} end)
      end

      field :unmarked, :string do
        resolve(fn _, _ -> {:ok, nil} end)
      end

      field :profile, :profile do
        arg(:handle, :string)

        resolve(fn args, _ -> {:ok, %{handle: args[:handle]}} end)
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

  test "leaves values that are not null unchanged" do
    assert {:ok, %{data: %{"order" => "order", "tags" => ["tag"]}}} =
             Absinthe.run("{ order tags }", Schema)
  end

  test "a field that applies it and resolves to null gets an error at its path" do
    assert {:ok, %{data: %{"missingOrder" => nil}, errors: [error]}} =
             Absinthe.run("{ missingOrder }", Schema)

    assert error.message == "Cannot return null for semantically non-nullable field."
    assert error.path == ["missingOrder"]
    assert error.extensions == %{code: "INTERNAL_SERVER_ERROR"}
  end

  test "a field that does not apply it can resolve to null without an error" do
    assert {:ok, %{data: %{"unmarked" => nil}} = result} = Absinthe.run("{ unmarked }", Schema)
    refute Map.has_key?(result, :errors)
  end

  test "keeps the default resolver of a field without its own" do
    assert {:ok, %{data: %{"profile" => %{"handle" => "ada"}}} = result} =
             Absinthe.run(~s|{ profile(handle: "ada") { handle } }|, Schema)

    refute Map.has_key?(result, :errors)

    assert {:ok, %{data: %{"profile" => %{"handle" => nil}}, errors: [%{path: path}]}} =
             Absinthe.run("{ profile { handle } }", Schema)

    assert path == ["profile", "handle"]
  end

  test "keeps @constraints working in the same prototype" do
    assert {:ok, %{errors: [_]}} =
             Absinthe.run(~s|{ name(value: "ab") }|, Schema,
               pipeline_modifier: &ApplyConstraints.add_to_pipeline/2
             )
  end

  describe "rejects a level that is not a nullable position" do
    test "a field that is already non-null" do
      assert_raise Absinthe.Schema.Error, ~r/level 0 of field `order` is already non-null/, fn ->
        compile_schema(
          quote(do: field(:order, non_null(:string), directives: [:semantic_non_null]))
        )
      end
    end

    test "list items that are already non-null" do
      assert_raise Absinthe.Schema.Error, ~r/level 1 of field `tags` is already non-null/, fn ->
        compile_schema(
          quote(
            do:
              field(:tags, list_of(non_null(:string)),
                directives: [semantic_non_null: [levels: [1]]]
              )
          )
        )
      end
    end

    test "a level deeper than the field's lists" do
      assert_raise Absinthe.Schema.Error, ~r/level 1 of field `order` is not a position/, fn ->
        compile_schema(
          quote(do: field(:order, :string, directives: [semantic_non_null: [levels: [1]]]))
        )
      end
    end
  end

  defp compile_schema(field) do
    name = Module.concat(__MODULE__, "Invalid#{System.unique_integer([:positive])}")

    Code.eval_quoted(
      quote do
        defmodule unquote(name) do
          use Absinthe.Schema

          @prototype_schema AbsintheHelpers.Directives.Constraints

          query do
            unquote(field)
          end
        end
      end
    )
  end
end
