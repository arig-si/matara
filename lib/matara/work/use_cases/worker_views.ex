defmodule Matara.Work.UseCases.WorkerViews do
  @moduledoc false

  alias Matara.Work.Queries
  alias Matara.Work.UseCases

  def get_worker_view(scope, work_item_id) do
    with {:ok, item} <- UseCases.WorkItems.authorize_read(scope, :read_worker_view, work_item_id),
         do: Queries.WorkerView.view(scope, item)
  end

  def get_worker_wake(scope, work_item_id) do
    with {:ok, item} <- UseCases.WorkItems.authorize_read(scope, :read_wake, work_item_id),
         do: {:ok, Queries.WorkerView.wake(item)}
  end
end
