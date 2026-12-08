defmodule MataraWeb.WorkItemMcp.Repositories do
  @moduledoc false

  alias Matara.CrossContext
  alias Matara.Work.Evented
  alias MataraWeb.{Endpoint, GitController}

  @clone_guidance "\n\nUse the clone address only for your own Git operations. " <>
                    "Keep it out of results and answers. " <>
                    "Customers download deliverable repositories from the Work Order result."

  def call("create_repository", scope, %{"name" => name} = args) do
    case CrossContext.create_repository(scope, scope.subject_id, args) do
      {:ok, repository} ->
        note =
          if repository.deliverable,
            do:
              "\nIt is a deliverable: when the Work Order's own Work Item returns, a git bundle of it is attached to the return.",
            else: ""

        {:ok,
         "Created Repository #{name} in Work Order #{repository.work_order_id}, empty, with main as its default branch.\n" <>
           clone_line(repository) <>
           note <>
           @clone_guidance}

      {:error, %Ecto.Changeset{errors: errors}} = error ->
        case errors[:name] do
          {_, [{:constraint, :unique} | _]} ->
            {:error, "name is already in use by a Repository in this Work Order."}

          {_, _} ->
            {:error,
             "name must have 1 to 63 characters, start with a letter or digit, and contain only letters, digits, hyphens or underscores."}

          nil ->
            error
        end

      {:error, _} = error ->
        error
    end
  end

  def call("repositories", scope, _args) do
    with {:ok, item} <- Evented.get_work_item(scope, scope.subject_id),
         order_id = to_string(item.work_order_id),
         {:ok, lines} <- repository_lines(scope, order_id, %{}) do
      case lines do
        [] ->
          {:ok, "Work Order #{order_id} has no Repositories."}

        lines ->
          {:ok,
           IO.iodata_to_binary([
             "Repositories of Work Order #{order_id}:",
             lines,
             @clone_guidance
           ])}
      end
    end
  end

  defp repository_lines(scope, id, params) do
    with {:ok, %{data: repositories, next_after: next}} <-
           CrossContext.list_repositories(scope, id, params) do
      lines =
        Enum.map(repositories, fn repository ->
          mark = if repository.deliverable, do: " (deliverable)", else: ""
          "\n- Repository #{repository.name}#{mark}\n  #{clone_line(repository)}"
        end)

      if next do
        with {:ok, rest} <- repository_lines(scope, id, %{"after" => next}),
             do: {:ok, [lines | rest]}
      else
        {:ok, lines}
      end
    end
  end

  defp clone_line(repository),
    do: "Clone URL: #{GitController.clone_url(repository, Endpoint.runner_url())}"
end
