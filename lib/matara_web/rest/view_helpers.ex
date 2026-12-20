defmodule MataraWeb.Rest.ViewHelpers do
  @moduledoc false

  import MataraWeb.OpenApiRender, only: [render: 1, render: 2]

  def as_data(entity), do: %{data: render(entity)}

  def as_data(entity, schema), do: %{data: render(entity, schema)}

  def as_page(%{data: entities, next_after: next_after}),
    do: %{data: render(entities), next_after: next_after}

  def as_page(%{data: entities, next_after: next_after}, schema),
    do: %{data: Enum.map(entities, &render(&1, schema)), next_after: next_after}

  def as_history(page, schema), do: %{page | data: Enum.map(page.data, &render(&1, schema))}
end
