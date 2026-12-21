defmodule MataraWeb.CustomerMcp.Tools.CreateWorkOrder do
  @moduledoc "Submit title, request, floor_id and a positive budget_nano. Omit revision_id for the Floor default. Keep the returned id as work_order_id for get_work_order and the review tools. To delegate, give customer_id or customer_email, not both. Root Asks still go to the submitter. Approvals go to the designated customer."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.CustomerMcp.ToolResponse, only: [tool_response: 2]

  alias MataraWeb.CustomerMcp.WorkOrders

  schema do
    field :floor_id, :string,
      required: true,
      format: "uuid",
      description: "Floor UUID from list_floors.data[].id."

    field :title, :string,
      required: true,
      description: "Work Order title. Maximum 1000 grapheme clusters."

    field :request, :string,
      required: true,
      description: "Full text of the request. Maximum 100000 grapheme clusters."

    field :budget_nano, :integer,
      required: true,
      min: 1,
      max: 9_223_372_036_854_775_807,
      description: "Positive budget in nanodollars (1 USD is 1 billion)."

    field :revision_id, :string,
      format: "uuid",
      description: "UUID of a Revision on this Floor. Defaults to the Floor default Revision."

    field :profile, :string,
      regex: ~r/^[a-z][a-z0-9-]{0,63}$/,
      description: "Root Station Profile name. Defaults to the recommended Profile when present."

    field :acceptance, :string,
      description: "Criteria for accepting the result. Maximum 100000 grapheme clusters."

    field :due_on, :date, description: "Due date in YYYY-MM-DD."

    field :customer_id, :string,
      format: "uuid",
      description: "UUID of an existing User. Give at most one customer selector."

    field :customer_email, :string,
      description: "Email of a visible User. Give at most one customer selector."

    embeds_many :attachments,
      description:
        "Up to 100 attachments in supplied order, each with a label and either file_sha256 or url. Transfer Files using CLI or REST." do
      field :label, :string,
        required: true,
        description: "Attachment label. Maximum 200 grapheme clusters."

      field :file_sha256, :string,
        regex: ~r/^[0-9a-f]{64}$/,
        description: "Lowercase SHA-256 digest of an attachable File on this Floor."

      field :url, :string,
        format: "uri",
        description: "Absolute HTTP or HTTPS URL, up to 2048 grapheme clusters."
    end
  end

  @impl true
  def execute(params, frame) do
    result = WorkOrders.submit(frame.assigns.current_scope, params)
    {:reply, tool_response(result, frame), frame}
  end
end
