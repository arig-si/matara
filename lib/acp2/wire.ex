defmodule ACP2.Wire do
  @moduledoc false
  alias Ecto.Changeset

  def cast(%schema{} = struct, wire, fields),
    do: Changeset.cast(struct, attrs(schema, wire), fields, empty_values: [])

  def dump(struct) when is_struct(struct) do
    for {field, value} <- Map.from_struct(struct), value != nil, into: %{} do
      {key(field), dump(value)}
    end
  end

  def dump(list) when is_list(list), do: Enum.map(list, &dump/1)
  def dump(value), do: value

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
