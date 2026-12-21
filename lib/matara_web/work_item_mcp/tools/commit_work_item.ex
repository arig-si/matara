defmodule MataraWeb.WorkItemMcp.Tools.CommitWorkItem do
  @moduledoc "Commit to your Work Item at the end of handoff, stating your understanding. It is in work at once. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :understanding, :string,
      required: true,
      description: "Your understanding of the request. Maximum 100000 grapheme clusters."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, &1.subject_id, "commit", params))
  end
end
