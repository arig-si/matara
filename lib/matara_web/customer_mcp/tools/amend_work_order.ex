defmodule MataraWeb.CustomerMcp.Tools.AmendWorkOrder do
  @moduledoc "Reply to a root push-back or revise work in progress or paused. Give reply and any changed title, request or acceptance. Returns the Work Order; check the new handoff in root_work_item."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias MataraWeb.CustomerMcp.WorkOrders

  schema do
    field :work_order_id, :string,
      required: true,
      regex: ~r/^wo_[0-7][0-9a-hjkmnp-tv-z]{25}$/,
      description: "Work Order id, the id that create_work_order returns."

    field :reply, :string,
      required: true,
      description:
        "Reply or explanation of the amendment. Must contain a non-whitespace character. Maximum 100000 grapheme clusters."

    field :title, :string, description: "Work Order title. Maximum 1000 grapheme clusters."

    field :request, :string,
      description: "Full text of the request. Maximum 100000 grapheme clusters."

    field :acceptance, :string,
      description: "Criteria for accepting the result. Maximum 100000 grapheme clusters."
  end

  @impl true
  def execute(params, frame) do
    result = WorkOrders.act(frame.assigns.current_scope, "amend", params)
    {:reply, tool_response(result, frame), frame}
  end
end
