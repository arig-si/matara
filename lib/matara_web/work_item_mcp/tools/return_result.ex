defmodule MataraWeb.WorkItemMcp.Tools.ReturnResult do
  @moduledoc "Return your Work Item's result to its customer. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :result, :string,
      required: true,
      description: "The result."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, &1.subject_id, "return", params))
  end
end
