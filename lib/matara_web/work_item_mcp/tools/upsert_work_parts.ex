defmodule MataraWeb.WorkItemMcp.Tools.UpsertWorkParts do
  @moduledoc "Add and change Work Parts of your Work Item. A key you have not used creates a Work Part, which needs a title. A key you have used updates that Work Part, only in the fields you give. Work Parts you do not mention stay as they are. Returns all Work Parts, as list_work_parts does."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Arguments
  alias MataraWeb.WorkItemMcp.WorkParts

  schema do
    embeds_many :parts,
      required: true,
      description: "Up to 100 Work Parts to add or change." do
      field :key, :string,
        required: true,
        description:
          "Finds the Work Part in your Work Item and never changes. Maximum 64 grapheme clusters."

      field :title, :string,
        description:
          "What the step is. A new Work Part needs one. Maximum 1000 grapheme clusters."

      field :state, {:enum, ~w(planned started done cancelled), type: :string},
        description: "A new Work Part is planned unless you give another state."

      field :depends_on, {:list, :string},
        description:
          "Keys of the Work Parts of your Work Item that this one depends on. Replaces the keys given before."
    end
  end

  @impl true
  def execute(params, frame) do
    reply(frame, fn scope ->
      with {:ok, work_order, version} <-
             Work.upsert_work_parts(scope, scope.subject_id, Arguments.to_attrs(params)),
           :ok <- Work.await_work_parts(work_order.id, version),
           do: WorkParts.list(scope)
    end)
  end
end
