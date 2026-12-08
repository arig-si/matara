defmodule Matara.Work.Evented.WorkItems do
  @moduledoc """
  The reads of Work Items on the event-sourced side, all from the views.

  A person reads every Work Item. A runner reads its own Work Item, and the
  children and budget view of it. A runtime reads none.

  The allocation of a Work Item's budget is what it has not spent, less what
  its open children hold: each open child holds what it has not spent of its
  own budget, or nothing when it spent more.

  A troubled Work Item has not ended, and its runner is held, crashed, waiting
  or was found not responding.
  """

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.{Repo, Revisions}
  alias Matara.Work.Ids
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkItemWanted}

  @texts [:request_text, :acceptance_text, :commitment_text, :result_text]
  @preloads [:attachments, :runner, :wanted | @texts]

  def preloads, do: @preloads

  def readable(%Scope{kind: :person}), do: WorkItem

  def readable(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, id} -> from item in WorkItem, where: item.id == ^id
      :error -> none()
    end
  end

  def readable(_scope), do: none()

  def fetch(scope, id) do
    with {:ok, id} <- Ids.parse_work_item_id(id),
         %WorkItem{} = item <- Repo.get(readable(scope), id) do
      {:ok, item}
    else
      _ -> {:error, :not_found}
    end
  end

  def get(scope, id) do
    with {:ok, item} <- fetch(scope, id) do
      item = Repo.preload(item, @preloads)
      if scope.kind == :runner, do: {:ok, with_allocation(item)}, else: {:ok, item}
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
      |> Repo.all()

    %{allocation: allocation(item), children: children}
  end

  def titles(scope, work_order_id, ids) do
    ids = for id <- ids, {:ok, id} <- [Ids.parse_work_item_id(id)], do: id

    from(item in readable(scope),
      where: item.work_order_id == ^work_order_id and item.id in ^ids,
      select: {item.id, item.title}
    )
    |> Repo.all()
    |> Map.new(fn {id, title} -> {to_string(id), title} end)
  end

  def counts(scope, work_order_id) do
    from(item in readable(scope),
      left_join: runner in WorkItemRunner,
      on: runner.id == item.id,
      where: item.work_order_id == ^work_order_id,
      group_by: [item.station_id, item.state, not is_nil(runner.held)],
      order_by: [item.station_id, item.state, not is_nil(runner.held)],
      select: %{
        station_id: item.station_id,
        state: item.state,
        held: not is_nil(runner.held),
        count: count()
      }
    )
    |> Repo.all()
  end

  def troubled(scope, work_order_id) do
    from item in readable(scope),
      join: runner in WorkItemRunner,
      on: runner.id == item.id,
      left_join: wanted in WorkItemWanted,
      on: wanted.id == item.id,
      where: item.work_order_id == ^work_order_id and is_nil(item.ended_at),
      where:
        not is_nil(runner.held) or runner.silences > 0 or
          runner.actual["value"] in ^["crashed", "waiting"],
      select: %{
        id: item.id,
        station_id: item.station_id,
        title: item.title,
        state: item.state,
        runner: %{
          run: runner.run,
          held: runner.held,
          held_detail: wanted.hold_detail,
          silences: runner.silences,
          heard: runner.heard,
          actual: runner.actual,
          wanted: %{reason: wanted.reason, detail: wanted.detail, since: wanted.since}
        }
      }
  end

  defp none, do: from(item in WorkItem, where: false)
end
