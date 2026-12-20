defmodule MataraWeb.Rest.ViewHelpers do
  @moduledoc false

  alias ExOpenApiUtils.Mapper

  def as_data(entity), do: %{data: Mapper.to_map(entity)}

  def as_data(entity, schema), do: %{data: render(entity, schema)}

  def as_page(%{data: entities, next_after: next_after}),
    do: %{data: Mapper.to_map(entities), next_after: next_after}

  def as_page(%{data: entities, next_after: next_after}, schema),
    do: %{data: Enum.map(entities, &render(&1, schema)), next_after: next_after}

  def render(entity, schema) do
    keys = for {key, _property} <- schema.schema().properties, do: Atom.to_string(key)
    entity |> Mapper.to_map() |> Map.take(keys)
  end
end
