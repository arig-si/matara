defmodule Matara.Work.WorkOrdersScreen do
  @moduledoc """
  The Work Orders a person sees on the Work Orders screen, read from the views.

  A Work Order needs the person when it has an open Ask addressed to them, a
  waiting approval request they may answer, or when they are its customer and
  its root Work Item is in review or pushed back. It has waited since the
  earliest of those.

  The list comes in three sections, each read by its own query: the open Work
  Orders that need the person (`section` 0), the longest wait first; the other
  open ones (1), the newest first; and the ended ones (2), the most recently
  ended first.
  """

  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.{Floors, Repo}
  alias Matara.Work.{Approvals, Asks, WorkItemState}
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkOrder}

  @ended_states WorkItemState.ended_strings()
  @awaiting_customer ~w(in_review pushed_back)

  def list(%Scope{kind: :person} = scope, limit) do
    base = base(scope)

    {rows, rest} =
      [needing(base), other_open(base), ended(base)]
      |> Enum.reduce_while([], fn section, rows ->
        case limit + 1 - length(rows) do
          0 -> {:halt, rows}
          wanted -> {:cont, rows ++ Repo.all(limit(section, ^wanted))}
        end
      end)
      |> Enum.split(limit)

    {:ok, %{data: rows, more?: rest != []}}
  end

  defp needing(base) do
    from [work_order, root, wait: wait] in base,
      where: not is_nil(wait.work_order_id) and root.state not in @ended_states,
      order_by: [asc: wait.since, asc: work_order.id],
      select_merge: %{section: 0}
  end

  defp other_open(base) do
    from [work_order, root, wait: wait] in base,
      where: is_nil(wait.work_order_id) and root.state not in @ended_states,
      order_by: [desc: root.created_at, asc: work_order.id],
      select_merge: %{section: 1}
  end

  defp ended(base) do
    from [work_order, root] in base,
      where: root.state in @ended_states,
      order_by: [desc: root.ended_at, asc: work_order.id],
      select_merge: %{section: 2}
  end

  defp base(scope) do
    from work_order in WorkOrder,
      join: root in WorkItem,
      on: root.id == work_order.root_work_item_id,
      join: floor in ^Floors.floors_including_deleted(),
      on: floor.id == work_order.floor_id,
      left_join: runner in WorkItemRunner,
      on: runner.id == root.id,
      left_join: asks in subquery(Asks.open_addressed_by_work_order(scope)),
      on: asks.work_order_id == work_order.id,
      left_join: approvals in subquery(Approvals.waiting_by_work_order(scope)),
      on: approvals.work_order_id == work_order.id,
      left_join: wait in subquery(waits(scope)),
      as: :wait,
      on: wait.work_order_id == work_order.id,
      select: %{
        id: work_order.id,
        floor_id: work_order.floor_id,
        floor_name: floor.name,
        title: root.title,
        state: root.state,
        budget_nano: root.budget_nano,
        spent_nano: root.spent_nano,
        held: not is_nil(runner.held),
        held_kind: runner.held,
        created_at: root.created_at,
        ended_at: root.ended_at,
        ask_count: coalesce(asks.count, 0),
        approval_count: coalesce(approvals.count, 0)
      }
  end

  defp waits(scope) do
    asks = since(Asks.open_addressed_by_work_order(scope))
    approvals = since(Approvals.waiting_by_work_order(scope))

    customer =
      from work_order in WorkOrder,
        join: root in WorkItem,
        on: root.id == work_order.root_work_item_id,
        where:
          root.state in @awaiting_customer and
            coalesce(work_order.customer_id, work_order.submitted_by_user_id) ==
              type(^scope.subject_id, Ecto.UUID),
        select: %{work_order_id: work_order.id, at: root.state_changed_at}

    from wait in subquery(asks |> union_all(^approvals) |> union_all(^customer)),
      group_by: wait.work_order_id,
      select: %{work_order_id: wait.work_order_id, since: min(wait.at)}
  end

  defp since(by_work_order) do
    from waiting in subquery(by_work_order),
      select: %{work_order_id: waiting.work_order_id, at: waiting.oldest_at}
  end
end
