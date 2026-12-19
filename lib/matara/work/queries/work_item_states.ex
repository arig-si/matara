defmodule Matara.Work.Queries.WorkItemStates do
  @moduledoc false

  import Ecto.Query

  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended_strings()

  defmacrop since(item) do
    quote do: coalesce(unquote(item).state_changed_at, unquote(item).created_at)
  end

  def states(work_item_ids) do
    from item in WorkItem,
      where: item.id in ^work_item_ids,
      select: {item.id, %{state: item.state, since: since(item)}}
  end

  def ended(work_item_ids) do
    from item in WorkItem,
      where: item.id in ^work_item_ids and item.state in ^@ended_states,
      select: {item.id, item.ended_at}
  end

  def on_floor(floor_id, work_item_ids) do
    from item in WorkItem,
      join: work_order in WorkOrder,
      on: work_order.id == item.work_order_id,
      where: work_order.floor_id == ^floor_id,
      where: type(item.id, Ecto.UUID) in type(^work_item_ids, {:array, Ecto.UUID}),
      select: {item.id, item.work_order_id}
  end

  def list_on_floor(floor_id, including) do
    from item in WorkItem,
      join: work_order in WorkOrder,
      on: work_order.id == item.work_order_id,
      where: work_order.floor_id == ^floor_id,
      where: item.state not in ^@ended_states or item.id in ^including,
      select: %{
        id: item.id,
        work_order_id: item.work_order_id,
        station_id: item.station_id,
        profile: item.profile,
        state: item.state,
        since: since(item)
      }
  end
end
