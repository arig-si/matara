defmodule MataraWeb.WorkItemMcp.Tools.WorkOrder do
  @moduledoc "Read the Work Order your Work Item belongs to, with its root Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.WorkOrderResponse
  alias Matara.Work

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      item = Work.get_work_item!(scope, scope.subject_id)
      {:ok, render(Work.get_work_order!(scope, item.work_order_id), WorkOrderResponse)}
    end)
  end
end
