defmodule MataraWeb.WorkItemMcp.Tools.WorkItem do
  @moduledoc "Read your Work Item: its request, acceptance, state, budget, spend, attachments and Blockers."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.WorkItemDetailResponse
  alias Matara.Work

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      {:ok, render(Work.get_work_item!(scope, scope.subject_id), WorkItemDetailResponse)}
    end)
  end
end
