defmodule MataraWeb.OpenApiRender do
  @moduledoc "Renders a domain entity in an OpenAPI shape its context declares."

  alias ExOpenApiUtils.Mapper
  alias OpenApiSpex.Schema

  def render(entity), do: Mapper.to_map(entity)

  def render(entity, response), do: entity |> Mapper.to_map() |> shape(response)

  defp shape(map, %Schema{properties: properties}) when is_map(map) and is_map(properties) do
    for {key, property} <- properties,
        {:ok, value} <- [fetch(map, key)],
        into: %{},
        do: {Atom.to_string(key), shape(value, property)}
  end

  defp shape(list, %Schema{items: items}) when is_list(list),
    do: Enum.map(list, &shape(&1, items))

  defp shape(value, response) when is_atom(response) and not is_nil(response) and is_map(value),
    do: shape(value, response.schema())

  defp shape(value, _schema), do: value

  defp fetch(map, key) do
    with :error <- Map.fetch(map, Atom.to_string(key)), do: Map.fetch(map, key)
  end
end
