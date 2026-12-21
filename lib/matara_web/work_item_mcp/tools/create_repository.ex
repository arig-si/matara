defmodule MataraWeb.WorkItemMcp.Tools.CreateRepository do
  @moduledoc "Create an empty git Repository in your Work Order, with main as its default branch. Returns it with its clone_url. Use the clone_url only for your own Git operations and keep it out of results and answers. Customers download deliverable Repositories from the Work Order result."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.CrossContext
  alias MataraWeb.WorkItemMcp.Arguments
  alias MataraWeb.WorkItemMcp.CloneableRepository

  schema do
    field :name, :string,
      required: true,
      description:
        "Repository name, unique in the Work Order: 1 to 63 letters, digits, hyphens or underscores, starting with a letter or digit."

    field :deliverable, :boolean,
      default: false,
      description: "Attach a git bundle of it to the return of the Work Order's own Work Item."
  end

  @impl true
  def execute(params, frame) do
    reply(frame, fn scope ->
      with {:ok, repository} <-
             CrossContext.create_repository(scope, scope.subject_id, Arguments.to_attrs(params)),
           do: {:ok, CloneableRepository.render(repository)}
    end)
  end
end
