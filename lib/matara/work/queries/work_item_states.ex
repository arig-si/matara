defmodule Matara.Work.Queries.WorkItemStates do
  @moduledoc false

  import Ecto.Query

  alias Matara.Page
  alias Matara.Repo
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Ids
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended_strings()

  defmacrop since(item) do
    quote do: coalesce(unquote(item).state_changed_at, unquote(item).created_at)
  end

  def states(work_item_ids) do
    from(item in WorkItem,
      where: item.id in ^work_item_ids,
      select: {item.id, %{state: item.state, since: since(item)}}
    )
    |> Repo.all()
    |> Map.new()
  end

  def ended(work_item_ids) do
    from(item in WorkItem,
      where: item.id in ^work_item_ids and item.state in ^@ended_states,
      select: {item.id, item.ended_at}
    )
    |> Repo.all()
    |> Map.new()
  end

  def ended_by(%type{} = event) when type in [WorkItemAccepted, WorkItemCancelled] do
    root? =
      Repo.exists?(
        from work_order in WorkOrder,
          where:
            work_order.id == ^event.work_order_id and
              work_order.root_work_item_id == ^event.work_item_id
      )

    if root?, do: {:work_order, event.work_order_id}, else: {:work_item, event.work_item_id}
  end

  def ended_by(_event), do: nil

  def on_floor(floor_id, work_item_ids) do
    from(item in WorkItem,
      join: work_order in WorkOrder,
      on: work_order.id == item.work_order_id,
      where: work_order.floor_id == ^floor_id,
      where: type(item.id, Ecto.UUID) in type(^work_item_ids, {:array, Ecto.UUID}),
      select: {item.id, item.work_order_id}
    )
    |> Repo.all()
    |> Map.new()
  end

  def list_on_floor(floor_id, including, page) do
    Page.paginate(
      from(item in WorkItem,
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
      ),
      :id,
      page,
      & &1,
      Ids.work_item_id_format()
    )
  end
end
