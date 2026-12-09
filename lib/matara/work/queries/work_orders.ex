defmodule Matara.Work.Queries.WorkOrders do
  @moduledoc """
  The reads of Work Orders and of their History, from the views.

  A person reads every Work Order. A runner reads the Work Order of its own
  Work Item, and lists the Work Orders it is the root Work Item of. A runtime
  reads none. A runner reads the History entries of its own Work Item.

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
  alias Matara.{Floors, Input, Page, Repo}
  alias Matara.Work.{Approvals, History, Ids, Queries, WorkItemState}
  alias Matara.Work.Views.{WorkItem, WorkItemRunner, WorkOrder, WorkOrderHistoryEntry}

  @ended_states WorkItemState.ended_strings()
  @awaiting_customer ~w(in_review pushed_back)

  def get_work_order(scope, id) do
    with {:ok, id} <- Ids.parse_work_order_id(id),
         %WorkOrder{} = work_order <-
           scope
           |> fetchable()
           |> with_root()
           |> where([o], o.id == ^id)
           |> Repo.one() do
      {:ok, work_order}
    else
      _ -> {:error, :not_found}
    end
  end

  def list_work_orders(scope, page) do
    with {:ok, filters} <-
           Input.parse_input(page, [floor_id: :id, order: ~w(asc desc)], [:floor_id, :order]),
         {:ok, page} <-
           scope
           |> listable()
           |> with_root()
           |> where_floor(filters[:floor_id])
           |> Page.paginate(:id, page, & &1, Ids.work_order_id_format(), direction(filters)) do
      {:ok, %{page | next_after: page.next_after && to_string(page.next_after)}}
    end
  end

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

  def list_history(scope, work_order_id, page) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         {:ok, filters} <- Input.parse_input(page, [order: ~w(asc desc)], [:order]),
         {:ok, query} <- history_kinds(readable_history(scope), page["kind"]),
         {:ok, page} <-
           query
           |> where([entry], entry.work_order_id == ^id)
           |> Page.paginate_by_seq(page, direction(filters), & &1) do
      {:ok, %{page | data: History.put_texts(page.data)}}
    end
  end

  def history_kinds, do: History.kinds()

  def subscribe_history(scope, work_order_id) do
    with {:ok, id} <- visible_work_order_id(scope, work_order_id),
         do: Phoenix.PubSub.subscribe(Matara.PubSub, History.topic(id))
  end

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

  def needs_you_work_order_count(%Scope{kind: :person} = scope) do
    asks = select(Queries.Asks.open_addressed(scope), [ask], %{work_order_id: ask.work_order_id})

    approvals =
      from request in Approvals.answerable(scope),
        where: request.state == "waiting",
        select: %{work_order_id: request.work_order_id}

    Repo.one(from work_order in subquery(union(asks, ^approvals)), select: count())
  end

  def needs_you_work_order_count(_scope), do: 0

  def list_screen_work_orders(%Scope{kind: :person} = scope, limit) do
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
      left_join: asks in subquery(Queries.Asks.open_addressed_by_work_order(scope)),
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
    asks = since(Queries.Asks.open_addressed_by_work_order(scope))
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

  defp fetchable(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        own = from item in WorkItem, where: item.id == ^item_id, select: item.work_order_id
        from work_order in WorkOrder, where: work_order.id in subquery(own)

      :error ->
        none()
    end
  end

  defp fetchable(scope), do: listable(scope)

  defp listable(%Scope{kind: :person}), do: WorkOrder

  defp listable(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from work_order in WorkOrder, where: work_order.root_work_item_id == ^item_id

      :error ->
        none()
    end
  end

  defp listable(_scope), do: none()

  defp none, do: from(work_order in WorkOrder, where: false)

  defp with_root(query) do
    from work_order in query,
      left_join: root in assoc(work_order, :root_work_item),
      preload: [
        root_work_item:
          {root, [:request_text, :acceptance_text, :commitment_text, :result_text, :runner]}
      ]
  end

  defp where_floor(query, nil), do: query
  defp where_floor(query, floor_id), do: where(query, [o], o.floor_id == ^floor_id)

  defp direction(%{order: "desc"}), do: :desc
  defp direction(_filters), do: :asc

  defp readable_history(%Scope{kind: :runner, subject_id: item_id}) do
    case Ids.parse_work_item_id(item_id) do
      {:ok, item_id} ->
        from entry in WorkOrderHistoryEntry, where: entry.work_item_id == ^item_id

      :error ->
        from(entry in WorkOrderHistoryEntry, where: false)
    end
  end

  defp readable_history(_scope), do: WorkOrderHistoryEntry

  defp history_kinds(query, nil), do: {:ok, query}

  defp history_kinds(query, kinds) do
    kinds = if is_binary(kinds), do: String.split(kinds, ","), else: List.wrap(kinds)

    if kinds != [] and Enum.all?(kinds, &(&1 in History.kinds())),
      do: {:ok, where(query, [entry], entry.kind in ^kinds)},
      else: Input.invalid_input(:kind, "must contain History kinds")
  end
end
