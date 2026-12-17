defmodule AbsintheHelpers.Phases.ApplyTransformsTest do
  use ExUnit.Case, async: true
  use Mimic

  alias AbsintheHelpers.Phases.ApplyConstraints
  alias AbsintheHelpers.Phases.ApplyTransforms
  alias AbsintheHelpers.TestResolver
  alias AbsintheHelpers.Transforms.Increment
  alias AbsintheHelpers.Transforms.ToInteger
  alias AbsintheHelpers.Transforms.Trim

  describe "apply transforms phase" do
    defmodule BlankToNil do
      @behaviour AbsintheHelpers.Transform

      def call(item = %{data: ""}, _opts), do: {:ok, %{item | data: nil}}
      def call(item, _opts), do: {:ok, item}
    end

    defmodule TestSchema do
      use Absinthe.Schema

      query do
        field :get_booking, non_null(:string) do
          resolve(&TestResolver.run/3)
        end
      end

      mutation do
        field(:create_notes, :string) do
          arg(:notes, list_of(non_null(:note_input)))

          resolve(&TestResolver.run/3)
        end

        field(:create_grid, :string) do
          arg(:grid, list_of(list_of(:note_input)))

          resolve(&TestResolver.run/3)
        end

        field(:create_booking, :string) do
          arg(:customer_id, non_null(:id), __private__: [meta: [transforms: [Trim, ToInteger]]])

          arg(:service, non_null(:service_input))

          resolve(&TestResolver.run/3)
        end
      end

      input_object :note_input do
        field(:ref, :id, meta: [transforms: [Trim, ToInteger]])
        field(:limit, :id, default_value: 5, meta: [transforms: [ToInteger]])

        field(:note, :string,
          meta: [transforms: [AbsintheHelpers.Phases.ApplyTransformsTest.BlankToNil]]
        )
      end

      input_object :service_input do
        field(:employee_id, :id, meta: [transforms: [ToInteger]])

        field(:override_ids, non_null(list_of(non_null(:id)))) do
          meta(transforms: [Trim, ToInteger])
        end

        field(:accumulator, :string) do
          meta(transforms: [ToInteger, {Increment, 3}])
        end
      end

      def run_query(query, variables \\ %{}) do
        Absinthe.run(
          query,
          __MODULE__,
          variables: variables,
          pipeline_modifier: &ApplyTransforms.add_to_pipeline/2
        )
      end
    end

    test "applies transforms to graphql document" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{
                   customer_id: 1,
                   service: %{
                     employee_id: 456,
                     override_ids: [1, 2, 3],
                     accumulator: 4
                   }
                 }

          {:ok, ""}
        end
      )

      query = """
      mutation {
        create_booking(
          customer_id: "  1 ",
          service: {
            employee_id: "456",
            override_ids: ["1", "  2", "3"]
            accumulator: "1"
          }
        )
      }
      """

      assert TestSchema.run_query(query) == {:ok, %{data: %{"create_booking" => ""}}}
    end

    test "applies transforms to values given as variables" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{
                   customer_id: 1,
                   service: %{
                     employee_id: 456,
                     override_ids: [1, 2, 3],
                     accumulator: 4
                   }
                 }

          {:ok, ""}
        end
      )

      query = """
      mutation($customerId: ID!, $service: ServiceInput!) {
        create_booking(customer_id: $customerId, service: $service)
      }
      """

      variables = %{
        "customerId" => "  1 ",
        "service" => %{
          "employeeId" => "456",
          "overrideIds" => ["1", "  2", "3"],
          "accumulator" => "1"
        }
      }

      assert TestSchema.run_query(query, variables) == {:ok, %{data: %{"create_booking" => ""}}}
    end

    test "applies transforms to a list given as a variable" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input.service.override_ids == [1, 2]
          {:ok, ""}
        end
      )

      query = """
      mutation($ids: [ID!]!) {
        create_booking(customer_id: "1", service: {override_ids: $ids})
      }
      """

      assert TestSchema.run_query(query, %{"ids" => ["1", " 2"]}) ==
               {:ok, %{data: %{"create_booking" => ""}}}
    end

    test "reports failures of values given as variables at their paths" do
      query = """
      mutation($customerId: ID!, $service: ServiceInput!) {
        create_booking(customer_id: $customerId, service: $service)
      }
      """

      variables = %{
        "customerId" => "bad",
        "service" => %{"employeeId" => "456", "overrideIds" => ["1", "abc123"]}
      }

      assert {:ok, %{errors: errors}} = TestSchema.run_query(query, variables)

      assert Enum.map(errors, &{&1.code, &1.path}) == [
               {:invalid_integer, ["customer_id"]},
               {:invalid_integer, ["service", "overrideIds", 1]}
             ]
    end

    test "applies transforms to a variable used as an item of a list" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{notes: [%{ref: 7, limit: 5}, %{ref: 8, limit: 5}]}
          {:ok, ""}
        end
      )

      query = """
      mutation($note: NoteInput!) {
        create_notes(notes: [$note, {ref: "8"}])
      }
      """

      assert TestSchema.run_query(query, %{"note" => %{"ref" => " 7 "}}) ==
               {:ok, %{data: %{"create_notes" => ""}}}
    end

    test "leaves the default of a field the variable does not give as it is" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{notes: [%{ref: 7, limit: 5}]}
          {:ok, ""}
        end
      )

      query = """
      mutation($notes: [NoteInput!]) {
        create_notes(notes: $notes)
      }
      """

      assert TestSchema.run_query(query, %{"notes" => [%{"ref" => "7"}]}) ==
               {:ok, %{data: %{"create_notes" => ""}}}
    end

    test "applies transforms to the default value of a variable" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{notes: [%{ref: 7, limit: 5}]}
          {:ok, ""}
        end
      )

      query = """
      mutation($notes: [NoteInput!] = [{ref: " 7 "}]) {
        create_notes(notes: $notes)
      }
      """

      assert TestSchema.run_query(query) == {:ok, %{data: %{"create_notes" => ""}}}
    end

    test "leaves the default of a field of a single object given for a list" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{notes: [%{ref: 7, limit: 5}]}
          {:ok, ""}
        end
      )

      query = """
      mutation($notes: [NoteInput!]) {
        create_notes(notes: $notes)
      }
      """

      assert TestSchema.run_query(query, %{"notes" => %{"ref" => "7"}}) ==
               {:ok, %{data: %{"create_notes" => ""}}}
    end

    test "applies transforms to variable fields given by their snake_case names" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input.service == %{override_ids: [1, 2]}
          {:ok, ""}
        end
      )

      query = """
      mutation($service: ServiceInput!) {
        create_booking(customer_id: "1", service: $service)
      }
      """

      assert TestSchema.run_query(query, %{"service" => %{"override_ids" => ["1", " 2"]}}) ==
               {:ok, %{data: %{"create_booking" => ""}}}
    end

    test "leaves out a field of a variable that a transform turns into nil" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{notes: [%{ref: 7, limit: 5}]}
          {:ok, ""}
        end
      )

      query = """
      mutation($notes: [NoteInput!]) {
        create_notes(notes: $notes)
      }
      """

      assert TestSchema.run_query(query, %{"notes" => [%{"ref" => "7", "note" => ""}]}) ==
               {:ok, %{data: %{"create_notes" => ""}}}
    end

    test "applies transforms to a single object given for a list of lists" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input == %{grid: [%{ref: 7, limit: 5}]}
          {:ok, ""}
        end
      )

      query = """
      mutation($grid: [[NoteInput]]) {
        create_grid(grid: $grid)
      }
      """

      assert TestSchema.run_query(query, %{"grid" => %{"ref" => "7"}}) ==
               {:ok, %{data: %{"create_grid" => ""}}}
    end

    test "keeps the transform of a variable used as a list item when constraints run after" do
      expect(
        TestResolver,
        :run,
        fn _, input, _ ->
          assert input.service.override_ids == [7]
          {:ok, ""}
        end
      )

      query = """
      mutation($id: ID!) {
        create_booking(customer_id: "1", service: {override_ids: [$id]})
      }
      """

      assert Absinthe.run(query, TestSchema,
               variables: %{"id" => " 7"},
               pipeline_modifier: fn pipeline, opts ->
                 pipeline
                 |> ApplyTransforms.add_to_pipeline(opts)
                 |> ApplyConstraints.add_to_pipeline(opts)
               end
             ) == {:ok, %{data: %{"create_booking" => ""}}}
    end

    test "reports a failure in the middle of a chain of transforms" do
      query = """
      mutation {
        create_booking(
          customer_id: "1",
          service: {employee_id: "456", override_ids: ["1"], accumulator: "abc"}
        )
      }
      """

      assert {:ok, %{errors: [%{code: :invalid_integer, path: ["service", "accumulator"]}]}} =
               TestSchema.run_query(query)
    end

    test "propagates errors from transforms" do
      query = """
      mutation {
        create_booking(
          customer_id: "bad",
          service: {
            employee_id: "456",
            override_ids: ["1", "abc123", "3"],
            accumulator: "1"
          }
        )
      }
      """

      assert TestSchema.run_query(query) ==
               {:ok,
                %{
                  errors: [
                    %{
                      details: %{},
                      message: :invalid_integer,
                      code: :invalid_integer,
                      group_code: :BAD_USER_INPUT,
                      locations: [%{line: 3, column: 5}],
                      path: ["customer_id"]
                    },
                    %{
                      details: %{},
                      message: :invalid_integer,
                      code: :invalid_integer,
                      group_code: :BAD_USER_INPUT,
                      locations: [%{line: 6, column: 7}],
                      path: ["service", "override_ids", 1]
                    }
                  ]
                }}
    end
  end
end
