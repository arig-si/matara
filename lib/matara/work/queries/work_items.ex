defmodule Matara.Work.Queries.WorkItems do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Ids
  alias Matara.Repo
  alias Matara.Work.Queries
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkOrder

  @texts [:request_text, :acceptance_text, :commitment_text, :result_text]
  @preloads [:attachments, :blockers | @texts]

  def preloads, do: @preloads

  def fetch(id) do
    with {:ok, id} <- Ids.parse_work_item_id(id),
         %WorkItem{} = item <- Repo.get(WorkItem, id) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  def runner_item(%Scope{kind: :runner, principal: %Principal{id: id}}) do
    case find_item(id) do
      {:ok, item} -> item
      {:error, :not_found} -> nil
    end
  end

  def runner_item(_scope), do: nil

  def blocker_raised?(id), do: Repo.exists?(where(Blocker, id: ^id))

  def find_item(work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         %{} = item <-
           Repo.one(
             from item in WorkItem,
               join: work_order in WorkOrder,
               on: work_order.id == item.work_order_id,
               where: item.id == ^id,
               select: %{
                 id: item.id,
                 work_order_id: item.work_order_id,
                 parent_id: item.parent_id,
                 station_id: item.station_id,
                 customer_station_id: item.customer_station_id,
                 worker: item.worker,
                 state: item.state,
                 attempt: item.attempt,
                 floor_id: work_order.floor_id,
                 revision_id: work_order.revision_id
               }
           ) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  def children(parent_id), do: from(child in WorkItem, where: child.parent_id == ^parent_id)

  def allocation(item) do
    held =
      from(child in children(item.id),
        where: is_nil(child.ended_at),
        select: {child.budget_nano, child.spent_nano}
      )
      |> Repo.all()
      |> Enum.map(fn {budget, spent} -> max(0, budget - spent) end)
      |> Enum.sum()

    %{
      budget_nano: item.budget_nano,
      spent_nano: item.spent_nano,
      held_nano: held,
      unallocated_nano: item.budget_nano - item.spent_nano - held
    }
  end

  def budget(item) do
    names = Queries.WorkOrders.station_names(item.work_order_id)

    children =
      from(child in children(item.id),
        order_by: child.id,
        select: {child.station_id, map(child, [:id, :title, :budget_nano, :spent_nano, :state])}
      )
      |> Repo.all()
      |> Enum.map(fn {station_id, child} ->
        Map.put(child, :supplier, Map.fetch!(names, station_id))
      end)

    %{allocation: allocation(item), children: children}
  end

  def troubled(work_order_id, other_troubled_ids) do
    blocked = from(blocker in Blocker.open(), select: blocker.work_item_id)

    from item in WorkItem,
      where: item.work_order_id == ^work_order_id and is_nil(item.ended_at),
      where: item.id in subquery(blocked) or item.id in subquery(other_troubled_ids),
      select: %{
        id: item.id,
        station_id: item.station_id,
        title: item.title,
        state: item.state,
        item: item
      }
  end

  def no_other_troubled_ids, do: from(item in WorkItem, where: false, select: item.id)

  def with_blockers(%{data: rows} = page) do
    items = rows |> Enum.map(& &1.item) |> Repo.preload(:blockers)

    data =
      Enum.zip_with(rows, items, fn row, item ->
        row |> Map.delete(:item) |> Map.put(:blockers, item.blockers)
      end)

    %{page | data: data}
  end
end
