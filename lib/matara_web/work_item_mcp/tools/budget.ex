defmodule MataraWeb.WorkItemMcp.Tools.Budget do
  @moduledoc "See your budget, spend, the budget held by the Work Items you created and what is unallocated, with those Work Items."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.WorkItemAllocationResponse
  alias Matara.Work

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      with {:ok, allocation} <- Work.fetch_budget(scope, scope.subject_id),
           do: {:ok, render(allocation, WorkItemAllocationResponse)}
    end)
  end
end
