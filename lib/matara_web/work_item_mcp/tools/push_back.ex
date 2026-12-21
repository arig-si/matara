defmodule MataraWeb.WorkItemMcp.Tools.PushBack do
  @moduledoc "Push back on your Work Item during handoff, giving your reasons. End your turn: your customer's reply arrives in your inbox. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :reasons, :string,
      required: true,
      description:
        "Why the request cannot be committed to as it is. Maximum 100000 grapheme clusters."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, &1.subject_id, "push_back", params))
  end
end
