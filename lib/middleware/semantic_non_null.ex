defmodule AbsintheHelpers.Middleware.SemanticNonNull do
  @moduledoc """
  Enforces `@semanticNonNull`: a field that applies it and resolves to `nil`
  without an error gets an `INTERNAL_SERVER_ERROR` error at its path, so its
  `null` always comes with a matching error.

  Only level 0, the field's own value, is enforced. A list item that is `nil`
  cannot be given its own error by middleware on the field.

  Add it to every field from the schema's `middleware/3`; it only attaches to
  fields that apply the directive:

      def middleware(middleware, field, _object) do
        AbsintheHelpers.Middleware.SemanticNonNull.add(middleware, field)
      end
  """

  @behaviour Absinthe.Middleware

  alias Absinthe.Resolution

  @message "Cannot return null for semantically non-nullable field."

  @spec add([Absinthe.Middleware.spec()], Absinthe.Type.Field.t()) :: [
          Absinthe.Middleware.spec()
        ]
  def add(middleware, %{__private__: private}) do
    if Keyword.has_key?(private, :semantic_non_null),
      do: middleware ++ [__MODULE__],
      else: middleware
  end

  @impl Absinthe.Middleware
  def call(resolution = %Resolution{state: :resolved, errors: [], value: nil}, _config) do
    Resolution.put_result(
      resolution,
      {:error, %{message: @message, extensions: %{code: "INTERNAL_SERVER_ERROR"}}}
    )
  end

  def call(resolution, _config), do: resolution
end
