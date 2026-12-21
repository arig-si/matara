defmodule MataraWeb.WorkItemMcp.Tools.CreateWorkItem do
  @moduledoc "Create a child Work Item for a Station you send to, using your budget. Without a profile, the supplier's recommended Profile is used. Returns the new Work Item; keep its id as work_item_id for the tools that act on it."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.WorkItemResponse
  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Arguments

  schema do
    field :supplier, :string,
      required: true,
      description: "Name of a Station from stations."

    field :title, :string,
      required: true,
      description: "Title of the Work Item. Maximum 1000 grapheme clusters."

    field :request, :string,
      required: true,
      description: "Full text of the request. Maximum 100000 grapheme clusters."

    field :acceptance, :string,
      required: true,
      description: "Criteria for accepting the result. Maximum 100000 grapheme clusters."

    field :budget_nano, :integer,
      required: true,
      min: 1,
      max: 9_223_372_036_854_775_807,
      description:
        "Positive budget in nanodollars (1 USD is 1 billion), taken from your own budget."

    field :profile, :string,
      regex: ~r/^[a-z][a-z0-9-]{0,63}$/,
      description: "Name of a Profile of the supplier. Defaults to its recommended Profile."

    embeds_many :attachments,
      description:
        "Up to 100 attachments in supplied order, each with a label and either file_sha256 or url." do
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
    reply(frame, fn scope ->
      id = to_string(Work.new_work_item_id())
      attrs = params |> Arguments.to_attrs() |> Map.put("id", id)

      with {:ok, work_order, version} <-
             Work.create_child_work_item(scope, scope.subject_id, attrs),
           :ok <- Work.await_work_items(work_order.id, version),
           :ok <- Work.await_attachments(work_order.id, version),
           {:ok, child} <- Work.acted_work_item(id),
           do: {:ok, render(child, WorkItemResponse)}
    end)
  end
end
