defmodule MataraWeb.WorkItemMcp.Tools.AmendWorkItem do
  @moduledoc "Amend a Work Item you created, or reply to its supplier's push back. Without a change it keeps the item as it is. An amended item goes back to handoff. Returns the Work Item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias MataraWeb.WorkItemMcp.WorkItems

  schema do
    field :work_item_id, :string,
      required: true,
      regex: ~r/^wi_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Id of a Work Item you created, as create_work_item returns it."

    field :reply, :string,
      required: true,
      description: "Your reply to the supplier's push back, or why you amend."

    field :title, :string, description: "New title."

    field :request, :string, description: "New request."

    field :acceptance, :string, description: "New acceptance criteria."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, &WorkItems.act(&1, params.work_item_id, "amend", params))
  end
end
