defmodule MataraWeb.WorkItemMcp.WorkParts do
  @moduledoc false

  import MataraWeb.OpenApiRender, only: [render: 2]

  alias Matara.OpenApiSchema.WorkPartResponse
  alias Matara.Work

  def list(scope) do
    with {:ok, parts} <- Work.list_work_parts(scope, scope.subject_id),
         do: {:ok, %{"data" => Enum.map(parts, &render(&1, WorkPartResponse))}}
  end
end
