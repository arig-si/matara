defmodule Matara.Work.Queries.Wanted do
  @moduledoc false

  import Ecto.Query

  alias Matara.Page
  alias Matara.Repo
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Ids
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkItemWanted
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended_strings()

  def wanted(work_item_ids) do
    from(wanted in WorkItemWanted, where: wanted.id in ^work_item_ids)
    |> Repo.all()
    |> Map.new(&{&1.id, WorkItemWanted.wanted(&1)})
  end

  def stopped(work_item_ids) do
    from(item in WorkItem,
      join: work_order in WorkOrder,
      on: work_order.id == item.work_order_id,
      join: root in WorkItem,
      on: root.id == work_order.root_work_item_id,
      where: item.id in ^work_item_ids,
      where: item.state in ^@ended_states or root.state in ^@ended_states,
      select: {item.id, item.state, item.ended_at, root.ended_at}
    )
    |> Repo.all()
    |> Map.new(fn {id, state, ended_at, root_ended_at} ->
      {id, if(state in @ended_states, do: ended_at, else: root_ended_at)}
    end)
  end

  def stopped?(work_item_id), do: stopped([work_item_id]) != %{}

  def stopped_by(%type{} = event) when type in [WorkItemAccepted, WorkItemCancelled] do
    root? =
      Repo.exists?(
        from work_order in WorkOrder,
          where:
            work_order.id == ^event.work_order_id and
              work_order.root_work_item_id == ^event.work_item_id
      )

    if root?, do: {:work_order, event.work_order_id}, else: {:work_item, event.work_item_id}
  end

  def stopped_by(_event), do: nil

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
      from(wanted in WorkItemWanted,
        join: item in WorkItem,
        on: item.id == wanted.id,
        join: work_order in WorkOrder,
        on: work_order.id == wanted.work_order_id,
        where: work_order.floor_id == ^floor_id,
        where: wanted.value != "stopped" or wanted.id in ^including,
        select: %{
          id: wanted.id,
          work_order_id: wanted.work_order_id,
          station_id: item.station_id,
          profile: item.profile,
          wanted: wanted
        }
      ),
      :id,
      page,
      &%{&1 | wanted: WorkItemWanted.wanted(&1.wanted)},
      Ids.work_item_id_format()
    )
  end
end
