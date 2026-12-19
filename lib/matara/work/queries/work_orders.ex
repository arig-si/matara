defmodule Matara.Work.Queries.WorkOrders do
  @moduledoc false

  import Ecto.Query

  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.Input
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Work.History
  alias Matara.Work.Queries
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.Views.WorkOrderHistoryEntry
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended_strings()

  def customer_work_order_ids(%Scope{kind: :user, subject_id: user_id}, work_order_ids) do
    Repo.all(
      from work_order in WorkOrder,
        where: work_order.id in ^work_order_ids,
        where:
          coalesce(work_order.customer_id, work_order.submitted_by_user_id) ==
            type(^user_id, Ecto.UUID),
        select: work_order.id
    )
  end

  def readable_by(queryable, %Scope{kind: :user}), do: queryable

  def readable_by(queryable, %Scope{kind: :runner, principal: %Principal{} = principal}) do
    {:ok, worker} = Principal.dump(principal)

    from work_order in queryable,
      as: :work_order,
      where:
        exists(
          from item in WorkItem,
            where: item.work_order_id == parent_as(:work_order).id and item.worker == ^worker
        )
  end

  def readable_by(queryable, _scope), do: where(queryable, false)

  def fetch(id) do
    case Repo.get(WorkOrder, id) do
      nil -> {:error, :not_found}
      work_order -> {:ok, work_order}
    end
  end

  def station_names(work_order_id) do
    {:ok, %{revision_id: revision_id}} = fetch(work_order_id)
    revision = Revisions.get_revision!(Scope.system(), revision_id)
    Map.new(revision.stations, &{&1.id, &1.name})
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
    |> Repo.preload(:reasons_text)
    |> case do
      [entry] ->
        %{
          reasons: entry.reasons_text && entry.reasons_text.body,
          round: entry.detail["round"],
          rounds: entry.detail["rounds"]
        }

      [] ->
        nil
    end
  end

  def no_other_waits do
    from work_order in WorkOrder,
      where: false,
      select: %{work_order_id: work_order.id, count: 0}
  end

  def floor_stats(floor_ids) do
    from work_order in WorkOrder,
      join: root in WorkItem,
      on: root.id == work_order.root_work_item_id,
      where: work_order.floor_id in ^floor_ids,
      group_by: work_order.floor_id,
      select: %{
        floor_id: work_order.floor_id,
        open: filter(count(work_order.id), root.state not in @ended_states),
        last_submitted_at: max(root.created_at)
      }
  end

  def screen_sections(scope, other_waits) do
    base = base(scope, other_waits)
    [open(base), ended(base)]
  end

  defp open(base) do
    from [work_order, root] in base,
      where: root.state not in @ended_states,
      order_by: [desc: root.created_at, asc: work_order.id],
      select_merge: %{section: 0}
  end

  defp ended(base) do
    from [work_order, root] in base,
      where: root.state in @ended_states,
      order_by: [desc: root.ended_at, asc: work_order.id],
      select_merge: %{section: 1}
  end

  defp base(scope, other_waits) do
    from work_order in WorkOrder,
      join: root in WorkItem,
      on: root.id == work_order.root_work_item_id,
      join: floor in ^Floors.floors_including_deleted(),
      on: floor.id == work_order.floor_id,
      left_join: blockers in subquery(open_blockers()),
      on: blockers.work_item_id == root.id,
      left_join: asks in subquery(Queries.Asks.open_addressed_by_work_order(scope)),
      on: asks.work_order_id == work_order.id,
      left_join: others in subquery(other_waits),
      on: others.work_order_id == work_order.id,
      select: %{
        id: work_order.id,
        floor_id: work_order.floor_id,
        floor_name: floor.name,
        title: root.title,
        state: root.state,
        budget_nano: root.budget_nano,
        spent_nano: root.spent_nano,
        blocked: not is_nil(blockers.work_item_id),
        created_at: root.created_at,
        ended_at: root.ended_at,
        ask_count: coalesce(asks.count, 0),
        other_wait_count: coalesce(others.count, 0)
      }
  end

  defp open_blockers do
    from blocker in Blocker.open(), distinct: true, select: %{work_item_id: blocker.work_item_id}
  end

  def with_root(query) do
    from work_order in query,
      left_join: root in assoc(work_order, :root_work_item),
      preload: [
        root_work_item:
          {root, [:request_text, :acceptance_text, :commitment_text, :result_text, :blockers]}
      ]
  end

  def history(other_entries) do
    entries =
      from entry in WorkOrderHistoryEntry,
        select: %{
          seq: entry.seq,
          work_order_id: entry.work_order_id,
          work_item_id: entry.work_item_id,
          at: entry.at,
          kind: entry.kind,
          actor: entry.actor,
          from_state: entry.from_state,
          to_state: entry.to_state,
          detail: entry.detail
        }

    from(entry in subquery(union_all(entries, ^other_entries)))
  end

  def no_other_history_entries do
    from entry in WorkOrderHistoryEntry,
      where: false,
      select: %{
        seq: entry.seq,
        work_order_id: entry.work_order_id,
        work_item_id: entry.work_item_id,
        at: entry.at,
        kind: entry.kind,
        actor: entry.actor,
        from_state: entry.from_state,
        to_state: entry.to_state,
        detail: entry.detail
      }
  end

  def with_texts(rows) do
    seqs = Enum.map(rows, & &1.seq)

    own =
      from(entry in WorkOrderHistoryEntry, where: entry.seq in ^seqs)
      |> Repo.all()
      |> Map.new(&{&1.seq, &1})

    rows
    |> Enum.map(fn row -> own[row.seq] || struct!(WorkOrderHistoryEntry, row) end)
    |> Repo.preload(WorkOrderHistoryEntry.__schema__(:associations))
  end

  def where_kinds(query, nil, _other_kinds), do: {:ok, query}

  def where_kinds(query, kinds, other_kinds) do
    kinds = if is_binary(kinds), do: String.split(kinds, ","), else: List.wrap(kinds)

    if kinds != [] and Enum.all?(kinds, &(&1 in History.kinds() or &1 in other_kinds)),
      do: {:ok, where(query, [entry], entry.kind in ^kinds)},
      else: Input.invalid_input(:kind, "must contain History kinds")
  end
end
