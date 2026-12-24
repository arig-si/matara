defmodule MataraWeb.WorkItemMcp.Tools.ListWorkParts do
  @moduledoc "List the Work Parts of your Work Item, in the order they were created."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkParts

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame), do: reply(frame, &WorkParts.list/1)
end
