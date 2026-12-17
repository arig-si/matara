defmodule MataraWeb.Rest.ViewHelpers do
  @moduledoc false

  alias ExOpenApiUtils.Mapper

  def as_data(entity), do: %{data: Mapper.to_map(entity)}

  def as_page(%{data: entities, next_after: next_after}),
    do: %{data: Mapper.to_map(entities), next_after: next_after}
end
