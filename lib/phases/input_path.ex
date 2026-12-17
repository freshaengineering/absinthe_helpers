defmodule AbsintheHelpers.Phases.InputPath do
  @moduledoc false

  alias Absinthe.Blueprint
  alias Absinthe.Blueprint.Input
  alias Absinthe.Type

  # From Absinthe 1.14 a value given for a variable is one `Input.Coerced` node holding the
  # whole coerced value, with no node for each input field or list item. The module is matched
  # by name because older Absinthe versions do not have it.
  @coerced Absinthe.Blueprint.Input.Coerced

  @doc """
  Calls `fun` with every argument and input field node of every field and directive in the
  document, children first, along with the node's path from its argument
  (`["input", "items", 0, "quantity"]`), and puts back the node `fun` returns.

  A value given for a variable is handed to `fun` as the nodes of a literal value, built from
  the coerced value and the type at its use, and the data `fun` leaves on them is put back
  into the coerced value.
  """
  def map(blueprint, fun) do
    env = %{schema: blueprint.schema, adapter: blueprint.adapter}

    Blueprint.prewalk(blueprint, fn
      node = %type{arguments: arguments}
      when type in [Blueprint.Document.Field, Blueprint.Directive] ->
        %{node | arguments: Enum.map(arguments, &walk(&1, [&1.name], fun, env))}

      node ->
        node
    end)
  end

  defp walk(
         node = %{input_value: value = %Input.Value{normalized: %{__struct__: @coerced}}},
         path,
         fun,
         env
       ) do
    case expand_coerced(value, env) do
      {:ok, expanded} ->
        expanded = %{expanded | normalized: walk_value(expanded.normalized, path, fun, env)}
        node = fun.(%{node | input_value: expanded}, path)
        %{node | input_value: restore_coerced(node.input_value, value)}

      :error ->
        fun.(node, path)
    end
  end

  defp walk(node = %{input_value: value = %Input.Value{normalized: normalized}}, path, fun, env) do
    fun.(
      %{node | input_value: %{value | normalized: walk_value(normalized, path, fun, env)}},
      path
    )
  end

  defp walk(node, _path, _fun, _env), do: node

  defp walk_value(object = %Input.Object{fields: fields}, path, fun, env) do
    %{object | fields: Enum.map(fields, &walk(&1, path ++ [&1.name], fun, env))}
  end

  defp walk_value(list = %Input.List{items: items}, path, fun, env) do
    items =
      items
      |> Enum.with_index()
      |> Enum.map(fn {item, index} -> walk_item(item, path ++ [index], fun, env) end)

    %{list | items: items}
  end

  defp walk_value(value, _path, _fun, _env), do: value

  defp walk_item(item = %Input.Value{normalized: %{__struct__: @coerced}}, path, fun, env) do
    case expand_coerced(item, env) do
      {:ok, expanded} ->
        walked = %{expanded | normalized: walk_value(expanded.normalized, path, fun, env)}
        restore_coerced(walked, item)

      :error ->
        item
    end
  end

  defp walk_item(item = %{normalized: normalized}, path, fun, env) do
    %{item | normalized: walk_value(normalized, path, fun, env)}
  end

  # The value of a variable as the nodes of a literal value of the type at its use
  defp expand_coerced(
         value = %Input.Value{data: data, normalized: %{result: {:ok, _, _, _}, raw: raw}},
         env
       ) do
    {:ok, %{value | normalized: expand(data, raw, value.schema_node, env), data: data}}
  end

  defp expand_coerced(_value, _env), do: :error

  # `original` is the value as it was before `expand_coerced/2`
  defp restore_coerced(expanded, original) do
    coerced = original.normalized
    {:ok, _data, lines, one_of} = coerced.result
    new_data = collapse(expanded)
    errors = collect_errors(expanded.normalized)

    coerced = %{
      coerced
      | result: {:ok, new_data, lines, one_of},
        errors: coerced.errors ++ errors
    }

    %{original | normalized: coerced, data: new_data}
  end

  defp expand(nil, _raw, _type, _env), do: %Input.Null{}

  defp expand(data, raw, type, env) do
    case unwrap_non_null(type, env) do
      %Type.List{of_type: item_type} when is_list(data) ->
        raws = raw_items(raw, length(data))

        %Input.List{
          items:
            data
            |> Enum.zip(raws)
            |> Enum.map(fn {item, item_raw} -> expand_value(item, item_raw, item_type, env) end)
        }

      # Absinthe wraps a single value given for a list in a list, once
      %Type.List{of_type: item_type} ->
        expand(data, raw, item_type, env)

      %Type.InputObject{fields: type_fields} when is_map(data) ->
        fields =
          for {identifier, field_data} <- data, field = type_fields[identifier] do
            case raw_field(raw, field, env) do
              :absent ->
                %Input.Field{
                  name: env.adapter.to_external_name(field.name, :field),
                  schema_node: field,
                  input_value: generated_value(field_data, field, env)
                }

              {name, field_raw} ->
                %Input.Field{
                  name: name,
                  schema_node: field,
                  input_value: expand_value(field_data, field_raw, field.type, env)
                }
            end
          end

        %Input.Object{fields: fields}

      _ ->
        # Constraints and transforms read the value of a scalar from its input value's data
        %Input.String{value: data}
    end
  end

  defp expand_value(data, raw, type, env) do
    %Input.Value{
      raw: nil,
      normalized: expand(data, raw, type, env),
      data: data,
      schema_node: resolve(type, env)
    }
  end

  # A field the variable does not give holds its default, as it does in a literal value, and
  # the phases leave a generated value as it is.
  defp generated_value(data, field, env) do
    %Input.Value{
      raw: nil,
      normalized: %Input.Generated{by: __MODULE__},
      data: data,
      schema_node: resolve(field.type, env)
    }
  end

  # `raw` is a decoded variable, or a literal of the document, whose values hold their content
  # in `content`. It is `:unknown` below a value of a shape that is not known. A field is absent
  # only when `raw` is known not to give it, and Absinthe takes a given name in either spelling.
  defp raw_field(raw, field, env) do
    case raw_content(raw) do
      given when is_map(given) and not is_struct(given) ->
        given
        |> Enum.find(fn {key, _} -> same_field?(key, field, env) end)
        |> case do
          nil -> :absent
          {key, value} -> {key, value}
        end

      %Input.Object{fields: given} ->
        case Enum.find(given, &same_field?(&1.name, field, env)) do
          nil -> :absent
          found -> {found.name, found.input_value}
        end

      _ ->
        {env.adapter.to_external_name(field.name, :field), :unknown}
    end
  end

  defp same_field?(key, field, env),
    do: env.adapter.to_internal_name(key, :field) == to_string(field.name)

  # Absinthe wraps a single value given for a list in a list
  defp raw_items(raw, count) do
    case raw_content(raw) do
      given when is_list(given) -> given
      %Input.List{items: items} -> items
      :unknown -> List.duplicate(:unknown, count)
      given when count == 1 -> [given]
      _ -> List.duplicate(:unknown, count)
    end
  end

  defp raw_content(%{content: content}), do: content
  defp raw_content(%Input.Value{normalized: normalized}), do: normalized
  defp raw_content(raw), do: raw

  defp unwrap_non_null(type, env) do
    case resolve(type, env) do
      %Type.NonNull{of_type: inner} -> unwrap_non_null(inner, env)
      resolved -> resolved
    end
  end

  defp resolve(type, %{schema: schema}) when is_atom(type) and not is_nil(type),
    do: Absinthe.Schema.lookup_type(schema, type)

  defp resolve(type, _env), do: type

  defp collapse(%Input.Value{normalized: %Input.List{items: items}}),
    do: Enum.map(items, &collapse/1)

  defp collapse(%Input.Value{normalized: %Input.Object{fields: fields}, data: data}) do
    Enum.reduce(fields, data, fn field, acc ->
      case {collapse(field.input_value), field.input_value.normalized} do
        {nil, %Input.Null{}} -> Map.put(acc, field.schema_node.identifier, nil)
        {nil, _} -> Map.delete(acc, field.schema_node.identifier)
        {value, _} -> Map.put(acc, field.schema_node.identifier, value)
      end
    end)
  end

  defp collapse(%Input.Value{data: data}), do: data

  defp collect_errors(%Input.Object{fields: fields, errors: errors}) do
    errors ++ Enum.flat_map(fields, &(&1.errors ++ collect_errors(&1.input_value.normalized)))
  end

  defp collect_errors(%Input.List{items: items}),
    do: Enum.flat_map(items, &collect_errors(&1.normalized))

  defp collect_errors(_value), do: []
end
