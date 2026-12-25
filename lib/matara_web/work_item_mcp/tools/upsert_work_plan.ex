defmodule MataraWeb.WorkItemMcp.Tools.UpsertWorkPlan do
  @moduledoc "Add and change Work Parts in the Work Plan of your Work Item. A key you have not used creates a Work Part, which needs a title. A key you have used updates that Work Part, only in the fields you give. Work Parts you do not mention stay as they are. Returns the whole Work Plan, as get_work_plan does."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.OpenApiRender, only: [render: 2]
  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.OpenApiSchema.WorkPlanResponse
  alias Matara.Planning
  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Arguments

  schema do
    embeds_many :parts,
      required: true,
      description: "The Work Parts to add or change. A Work Plan has at most 100." do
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
      with {:ok, work_item} <- Work.fetch_work_item(scope.subject_id),
           {:ok, work_plan} <-
             Planning.upsert_work_plan(scope, work_item, Arguments.to_attrs(params)),
           do: {:ok, render(work_plan, WorkPlanResponse)}
    end)
  end
end
