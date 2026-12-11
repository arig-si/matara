defmodule Matara.Work.Queries.WorkItems do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work.Ids
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkItemRunner
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.Worker

  @texts [:request_text, :acceptance_text, :commitment_text, :result_text]
  @preloads [:attachments, :runner, :wanted, :blockers | @texts]

  def preloads, do: @preloads

  def readable(%Scope{kind: :user}), do: WorkItem
  def readable(scope), do: Worker.work_items(scope)

  def fetch(id) do
    with {:ok, id} <- Ids.parse_work_item_id(id),
         %WorkItem{} = item <- Repo.get(WorkItem, id) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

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
                 revision_id: work_order.revision_id
               }
           ) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  def children(parent_id), do: from(child in WorkItem, where: child.parent_id == ^parent_id)

  def with_allocation(item), do: %{item | allocation: allocation(item)}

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
    children =
      Repo.all(
        from(child in children(item.id),
          join: station in ^Revisions.stations(),
          on: station.id == child.station_id,
          order_by: child.id,
          select: %{
            id: child.id,
            title: child.title,
            budget_nano: child.budget_nano,
            spent_nano: child.spent_nano,
            state: child.state,
            supplier: station.name
          }
        )
      )

    %{allocation: allocation(item), children: children}
  end

  def troubled(scope, work_order_id) do
    blocked = from(blocker in Blocker.open(), select: blocker.work_item_id)

    from item in readable(scope),
      left_join: runner in WorkItemRunner,
      on: runner.id == item.id,
      where: item.work_order_id == ^work_order_id and is_nil(item.ended_at),
      where:
        item.id in subquery(blocked) or runner.silences > 0 or
          runner.actual["value"] in ^["crashed", "waiting"],
      select: %{
        id: item.id,
        station_id: item.station_id,
        title: item.title,
        state: item.state,
        item: item,
        runner: %{
          run: runner.run,
          silences: runner.silences,
          heard: runner.heard,
          actual: runner.actual
        }
      }
  end

  def with_blockers(%{data: rows} = page) do
    items = rows |> Enum.map(& &1.item) |> Repo.preload(:blockers)

    data =
      Enum.zip_with(rows, items, fn row, item ->
        row |> Map.delete(:item) |> Map.put(:blockers, item.blockers)
      end)

    %{page | data: data}
  end
end
