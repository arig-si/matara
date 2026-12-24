defmodule MataraWeb.WorkItemMcp.Tools.GetWorkPlan do
  @moduledoc "Get the Work Plan of your Work Item: its Work Parts, each after the ones it depends on."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.WorkPlanResponse
  alias Matara.Planning
  alias Matara.Work

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      with {:ok, work_item} <- Work.fetch_work_item(scope.subject_id) do
        case Planning.get_work_plan(scope, work_item) do
          nil -> {:ok, %{"parts" => []}}
          work_plan -> {:ok, render(work_plan, WorkPlanResponse)}
        end
      end
    end)
  end
end
