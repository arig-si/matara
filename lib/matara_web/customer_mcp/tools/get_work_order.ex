defmodule MataraWeb.CustomerMcp.Tools.GetWorkOrder do
  @moduledoc "Get a Work Order by work_order_id: work_order_id, revision_id, floor_id, root_work_item_id, title, state, blocked, created_at, due_on, submitted_by, budget_nano, spent_nano, customer_id, request and acceptance."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]
  import MataraWeb.CustomerMcp.ToolScope, only: [refresh_scope: 1]

  import MataraWeb.Rest.ViewHelpers, only: [render: 2]

  alias Matara.OpenApiSchema.WorkOrderDetailResponse
  alias Matara.Work

  schema do
    field :work_order_id, :string,
      required: true,
      regex: ~r/^wo_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Order id returned as work_order_id by create_work_order."
  end

  @impl true
  def execute(%{work_order_id: id}, frame) do
    result =
      with {:ok, scope} <- refresh_scope(frame.assigns.current_scope),
           do: {:ok, payload(Work.get_work_order!(scope, id))}

    {:reply, tool_response(result, frame), frame}
  rescue
    Ecto.NoResultsError -> {:reply, tool_response({:error, :not_found}, frame), frame}
  end

  defp payload(work_order) do
    {id, detail} = work_order |> render(WorkOrderDetailResponse) |> Map.pop("id")
    detail |> Map.delete("approval_waiting") |> Map.put("work_order_id", id)
  end
end
