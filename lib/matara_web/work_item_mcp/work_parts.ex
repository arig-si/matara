defmodule MataraWeb.WorkItemMcp.WorkParts do
  @moduledoc false

  import MataraWeb.OpenApiRender, only: [render: 2]

  alias Matara.OpenApiSchema.WorkPartResponse

  def render(work_parts), do: %{"data" => Enum.map(work_parts, &render(&1, WorkPartResponse))}
end
