defmodule ACP2.Wire do
  @moduledoc false
  alias Ecto.Changeset

  def cast(%schema{} = struct, wire, fields),
    do: Changeset.cast(struct, attrs(schema, wire), fields, empty_values: [])

  def parse(%schema{} = struct, wire),
    do: struct |> schema.changeset(wire) |> Changeset.apply_action(:parse)

  def cast_readable_embed(%Changeset{data: %schema{}, params: params} = changeset, field) do
    key = Atom.to_string(field)

    params =
      case readable(schema.__schema__(:embed, field), params[key]) do
        nil -> Map.delete(params, key)
        wire -> Map.put(params, key, wire)
      end

    Changeset.cast_embed(%{changeset | params: params}, field)
  end

  def validate_list(changeset, field) do
    if is_list(changeset.params[Atom.to_string(field)]),
      do: changeset,
      else: Changeset.add_error(changeset, field, "is invalid")
  end

  def dump(struct) when is_struct(struct) do
    for {field, value} <- Map.from_struct(struct), value != nil, into: %{} do
      {key(field), dump(value)}
    end
  end

  def dump(list) when is_list(list), do: Enum.map(list, &dump/1)
  def dump(value), do: value

  defp readable(%{cardinality: :many, related: schema}, wire) when is_list(wire),
    do: Enum.filter(wire, &readable?(schema, &1))

  defp readable(%{cardinality: :one, related: schema}, wire),
    do: if(readable?(schema, wire), do: wire)

  defp readable(_embed, _wire), do: nil

  defp readable?(schema, wire), do: is_map(wire) and schema.changeset(struct(schema), wire).valid?

  defp attrs(schema, wire) when is_map(wire) do
    for field <- schema.__schema__(:fields),
        value <- [wire[key(field)]],
        value != nil,
        into: %{} do
      {Atom.to_string(field), value}
    end
  end

  defp attrs(_schema, _wire), do: %{}

  defp key(field) do
    [first | rest] = field |> Atom.to_string() |> String.split("_")
    Enum.join([first | Enum.map(rest, &String.capitalize/1)])
  end
end
