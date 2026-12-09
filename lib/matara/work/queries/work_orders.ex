defmodule Matara.Work.Queries.WorkOrders do
  @moduledoc """
  Queries of Work Orders and of their History, from the views.

  A person reads every Work Order. A runner reads the Work Order of its own
  Work Item, and lists the Work Orders it is the root Work Item of. A runner
  reads the History entries of its own Work Item.

  The Work Orders screen lists the Work Orders a person sees.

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
  alias Matara.{Floors, Input, Repo}
  alias Matara.Work.{History, Ids, Queries, WorkItemState}
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkOrder, WorkOrderHistoryEntry}

  @ended_states WorkItemState.ended_strings()
  @awaiting_customer ~w(in_review pushed_back)

  def visible_work_order_id(scope, id) do
    with {:ok, id} <- Ids.parse_work_order_id(id),
         id when not is_nil(id) <-
           Repo.one(
             from work_order in fetchable(scope),
               where: work_order.id == ^id,
               select: work_order.id
           ) do
      {:ok, id}
    else
      _ -> {:error, :not_found}
    end
  end

  def floor_has_work_orders?(floor_id),
    do: Repo.exists?(from work_order in WorkOrder, where: work_order.floor_id == ^floor_id)

  def subscribe_work_orders,
    do: Phoenix.PubSub.subscribe(Matara.PubSub, History.work_orders_topic())

  def history_kinds, do: History.kinds()

  def unsubscribe_history(work_order_id),
    do: Phoenix.PubSub.unsubscribe(Matara.PubSub, History.topic(work_order_id))

  def root_push_back(work_order_id) do
    from(entry in WorkOrderHistoryEntry,
      join: work_order in WorkOrder,
      on:
        work_order.id == entry.work_order_id and
          work_order.root_work_item_id == entry.work_item_id,
      where: work_order.id == ^work_order_id and entry.kind == "pushed_back",
      order_by: [desc: entry.seq],
      limit: 1
    )
    |> Repo.all()
    |> History.put_texts()
    |> case do
      [entry] ->
        %{
          reasons: entry.texts["reasons"],
          round: entry.detail["round"],
          rounds: entry.detail["rounds"]
        }

      [] ->
        nil
    end
  end

  def needs_you(scope) do
    asks = select(Queries.Asks.open_addressed(scope), [ask], %{work_order_id: ask.work_order_id})

    approvals =
      scope
      |> Queries.Approvals.answerable()
      |> Queries.Approvals.waiting()
      |> select([request], %{work_order_id: request.work_order_id})

    from work_order in subquery(union(asks, ^approvals)), select: count()
  end

  def floor_stats(scope, floor_ids) do
    from [work_order, root, wait: wait] in exclude(base(scope), :select),
      where: work_order.floor_id in ^floor_ids,
      group_by: work_order.floor_id,
      select: %{
        floor_id: work_order.floor_id,
        open: filter(count(work_order.id), root.state not in @ended_states),
        needs_you:
          filter(
            count(work_order.id),
            not is_nil(wait.work_order_id) and root.state not in @ended_states
          ),
        last_submitted_at: max(root.created_at)
      }
  end

  def screen_sections(scope) do
    base = base(scope)
    [needing(base), other_open(base), ended(base)]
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
      left_join: asks in subquery(Queries.Asks.open_addressed_by_work_order(scope)),
      on: asks.work_order_id == work_order.id,
      left_join: approvals in subquery(Queries.Approvals.waiting_by_work_order(scope)),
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
    asks = since(Queries.Asks.open_addressed_by_work_order(scope))
    approvals = since(Queries.Approvals.waiting_by_work_order(scope))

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

  def fetchable(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        own = from item in WorkItem, where: item.id == ^item_id, select: item.work_order_id
        from work_order in WorkOrder, where: work_order.id in subquery(own)

      :error ->
        none()
    end
  end

  def fetchable(scope), do: listable(scope)

  def listable(%Scope{kind: :person}), do: WorkOrder

  def listable(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from work_order in WorkOrder, where: work_order.root_work_item_id == ^item_id

      :error ->
        none()
    end
  end

  def listable(_scope), do: none()

  defp none, do: from(work_order in WorkOrder, where: false)

  def with_root(query) do
    from work_order in query,
      left_join: root in assoc(work_order, :root_work_item),
      preload: [
        root_work_item:
          {root, [:request_text, :acceptance_text, :commitment_text, :result_text, :runner]}
      ]
  end

  def readable_history(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from entry in WorkOrderHistoryEntry, where: entry.work_item_id == ^item_id

      :error ->
        from(entry in WorkOrderHistoryEntry, where: false)
    end
  end

  def readable_history(_scope), do: WorkOrderHistoryEntry

  def where_kinds(query, nil), do: {:ok, query}

  def where_kinds(query, kinds) do
    kinds = if is_binary(kinds), do: String.split(kinds, ","), else: List.wrap(kinds)

    if kinds != [] and Enum.all?(kinds, &(&1 in History.kinds())),
      do: {:ok, where(query, [entry], entry.kind in ^kinds)},
      else: Input.invalid_input(:kind, "must contain History kinds")
  end
end
