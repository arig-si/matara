defmodule MataraWeb.WorkItemMcp.Tools.GetWorkPlan do
  @moduledoc "Get a Work Plan: its Work Parts, each after the ones it depends on. Without work_item_id it is the Work Plan of your Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.WorkPlanResponse
  alias Matara.Planning
  alias Matara.Work

  schema do
    field :work_item_id, :string,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of a Work Item you created, as create_work_item returns it."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, fn scope ->
      case params[:work_item_id] do
        nil -> own_work_plan(scope)
        work_item_id -> sent_work_plan(scope, work_item_id)
      end
    end)
  end

  defp own_work_plan(scope) do
    with {:ok, work_item} <- Work.fetch_work_item(scope.subject_id) do
      case Planning.get_work_plan(scope, work_item) do
        nil -> {:ok, %{"parts" => []}}
        work_plan -> {:ok, render(work_plan, WorkPlanResponse)}
      end
    end
  end

  defp sent_work_plan(scope, work_item_id) do
    with {:ok, work_item} <- Work.fetch_work_item(work_item_id),
         %{} = work_plan <- Planning.get_work_plan(scope, work_item) do
      {:ok, render(work_plan, WorkPlanResponse)}
    else
      missing when missing in [nil, {:error, :not_found}] ->
        {:error, {:rule, "Work Item #{work_item_id} has no Work Plan you can read."}}
    end
  end
end
