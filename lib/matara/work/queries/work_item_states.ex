defmodule Matara.Work.Queries.WorkItemStates do
  @moduledoc false

  import Ecto.Query

  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended_strings()

  def list_on_floor(floor_id) do
    from item in WorkItem,
      join: work_order in WorkOrder,
      on: work_order.id == item.work_order_id,
      where: work_order.floor_id == ^floor_id,
      where: item.state not in ^@ended_states,
      select: %{id: item.id, state: item.state}
  end

  def worker_references do
    from item in WorkItem,
      where: item.worker_state in [:assigned, :working],
      select: item.worker_reference
  end
end
