defmodule Matara.Work.UseCases.WorkerViews do
  @moduledoc false

  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Queries
  alias Matara.Work.Views

  def get_worker_view(scope, work_item_id) do
    with {:ok, item} <- authorize(scope, :read_worker_view, work_item_id),
         do: Queries.WorkerView.view(scope, item)
  end

  def get_worker_wake(scope, work_item_id) do
    with {:ok, item} <- authorize(scope, :read_wake, work_item_id),
         do: {:ok, Queries.WorkerView.wake(item)}
  end

  defp authorize(scope, action, work_item_id) do
    with {:ok, item} <-
           Views.WorkItem |> Queries.WorkItems.readable_by(scope) |> Repo.fetch(work_item_id),
         :ok <- Bodyguard.permit(Work, action, scope, item),
         do: {:ok, item}
  end
end
