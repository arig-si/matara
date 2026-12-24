defmodule MataraWeb.WorkItemMcp.Tools.ListWorkParts do
  @moduledoc "List the Work Parts of your Work Item, in the order they were created."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Planning
  alias MataraWeb.WorkItemMcp.WorkParts

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      with {:ok, work_parts} <- Planning.list_work_parts(scope, scope.subject_id),
           do: {:ok, WorkParts.render(work_parts)}
    end)
  end
end
