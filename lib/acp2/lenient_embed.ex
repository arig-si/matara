defmodule ACP2.LenientEmbed do
  @moduledoc false
  import Ecto.Changeset

  def cast_valid_embed(%{data: %schema{}, params: params} = changeset, field) do
    key = Atom.to_string(field)

    params =
      case valid_part(schema.__schema__(:embed, field), params[key]) do
        nil -> Map.delete(params, key)
        valid -> Map.put(params, key, valid)
      end

    cast_embed(%{changeset | params: params}, field)
  end

  defp valid_part(%{cardinality: :many, related: schema}, items) when is_list(items),
    do: Enum.filter(items, &valid?(schema, &1))

  defp valid_part(%{cardinality: :one, related: schema}, attrs),
    do: if(valid?(schema, attrs), do: attrs)

  defp valid_part(_embed, _not_a_list), do: nil

  defp valid?(schema, attrs), do: is_map(attrs) and schema.changeset(struct(schema), attrs).valid?
end
