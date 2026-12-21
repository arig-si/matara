defmodule MataraWeb.WorkItemMcp.Tools.Repositories do
  @moduledoc "List the git Repositories of your Work Order, with their clone_url and whether they are deliverable. Use the clone_url only for your own Git operations and keep it out of results and answers."

  use Anubis.Server.Component, type: :tool

  import MataraWeb.WorkItemMcp.ToolResponse, only: [reply: 2]

  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.WorkItemMcp.CloneableRepository

  schema do
    %{}
  end

  @impl true
  def execute(_params, frame) do
    reply(frame, fn scope ->
      order_id = to_string(Work.get_work_item!(scope, scope.subject_id).work_order_id)

      with {:ok, repositories} <- list(scope, order_id, %{}),
           do: {:ok, %{"data" => Enum.map(repositories, &CloneableRepository.render/1)}}
    end)
  end

  defp list(scope, order_id, params) do
    with {:ok, %{data: repositories, next_after: next}} <-
           CrossContext.list_repositories(scope, order_id, params) do
      if next do
        with {:ok, rest} <- list(scope, order_id, %{"after" => next}),
             do: {:ok, repositories ++ rest}
      else
        {:ok, repositories}
      end
    end
  end
end
