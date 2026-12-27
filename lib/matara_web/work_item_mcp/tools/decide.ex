defmodule MataraWeb.WorkItemMcp.Tools.Decide do
  @moduledoc "Ask a decision model for quick judgments: give it some state and typed questions about it, and it answers each one. Returns in answers, under each question's id: for a noul `noul`, how likely yes is from 0 to 1; for a choice `choice`, for a score `score`, both with `confidence` and the `probabilities` of every option or level; or `refused` with the reason when the provider did not answer that question. Returns in provider who decided. Two providers can judge the same thing differently, so no other is tried when one fails."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.Execution
  alias MataraWeb.WorkItemMcp.Arguments

  @question %{
    type:
      {:required,
       {:meta, {:enum, ~w(noul choice score), type: :string},
        description:
          "noul: yes or no. choice: one of the options in criteria. score: one of the levels in criteria."}},
    instructions: {:required, {:meta, :string, description: "The question itself."}},
    criteria:
      {:meta, {:either, {{:map, :string}, {:list, :string}}},
       description:
         "For a choice: each option with what it means. For a score: the levels from lowest to highest. Leave it out for a noul."},
    files:
      {:meta, {:list, :string},
       description: "Paths in your Workbench of files only this question is about."}
  }

  schema do
    field :state, :string,
      required: true,
      description: "What every question is about, in text."

    field :files, {:list, :string},
      description:
        "Paths in your Workbench of files every question is about, such as an image. See which kinds the provider accepts."

    field :questions, {:map, :string, @question},
      required: true,
      description: "The questions, each under an id you choose. The answers come back under it."

    field :provider, :string,
      description: "The provider to decide with. Leave it out to use the first one by name."
  end

  @impl true
  def execute(params, frame) do
    request = Map.update!(params, :questions, &Arguments.to_attrs/1)
    reply(frame, &Execution.decide(&1, &1.subject_id, request))
  end
end
