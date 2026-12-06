defmodule Matara.Work.Queries.Inboxes do
  import Ecto.Query

  alias Matara.Repo
  alias Matara.Work.{Event, Inbox, Item}

  @inbox_hold_reasons Event.inbox_hold_reasons()
  @inbox_cursors %{item_id: :binary_id, cursor: :integer}

  def pending(%Item{} = item) do
    pending_by_item([item])[item.id]
  end

  def pending_by_item([]), do: %{}

  def pending_by_item([%{order_id: order_id} | _] = items) do
    items
    |> Enum.uniq_by(& &1.id)
    |> snapshots(order_id)
    |> Map.new(fn {id, inbox} -> {id, inbox.pending} end)
  end

  def snapshot(item), do: Map.fetch!(snapshots([item], item.order_id), item.id)

  defp snapshots(items, order_id) do
    held_children =
      items
      |> Enum.reject(&(&1.cursor == 0))
      |> case do
        [] ->
          %{}

        with_cursor ->
          order_id
          |> inbox_held_children(with_cursor)
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      end

    inboxes =
      Map.new(items, fn item ->
        {item.id, Inbox.new(item, inbox_terminal(item), Map.get(held_children, item.id, []))}
      end)

    order_id
    |> inbox_events(items)
    |> Enum.reduce(inboxes, fn {id, event}, inboxes ->
      Map.update!(inboxes, id, &Inbox.apply_event(&1, event))
    end)
  end

  def inbox_events(order_id, items) do
    child_kinds =
      ~w(returned pushed_back committed cancelled wanted_changed retried amended rejected)

    own_kinds = ~w(rejected budget_changed amended cursor_moved accepted cancelled)
    first_cursor = Enum.min_by(items, & &1.cursor).cursor

    Repo.all(
      from e in Event,
        join: item in Item,
        on: item.id == e.item_id,
        join: inbox in values(inbox_cursors(items), @inbox_cursors),
        on:
          e.seq > inbox.cursor and
            (e.item_id == inbox.item_id or item.parent_id == inbox.item_id),
        where: e.order_id == ^order_id and e.seq > ^first_cursor,
        where:
          (e.kind in ["ask_asked", "ask_answered"] and
             fragment("(?->>'target_item_id')::uuid", e.detail) == inbox.item_id) or
            (e.item_id == inbox.item_id and (e.kind in ^own_kinds or not is_nil(e.to_state))) or
            (item.parent_id == inbox.item_id and e.kind in ^child_kinds),
        order_by: e.seq,
        select: {inbox.item_id, {e, item.parent_id}}
    )
  end

  defp inbox_held_children(order_id, items) do
    Repo.all(
      from inbox in values(inbox_cursors(items), @inbox_cursors),
        as: :inbox,
        join: child in Item,
        as: :child,
        on: child.parent_id == inbox.item_id,
        inner_lateral_join:
          latest in subquery(
            from e in Event,
              where:
                e.order_id == ^order_id and e.item_id == parent_as(:child).id and
                  e.seq <= parent_as(:inbox).cursor,
              where:
                e.kind in ~w(retried amended rejected cancelled) or
                  (e.kind == "wanted_changed" and
                     fragment("?->>'reason'", e.detail) in ^@inbox_hold_reasons),
              order_by: [desc: e.seq],
              limit: 1,
              select: %{kind: e.kind}
          ),
        on: latest.kind == "wanted_changed",
        select: {inbox.item_id, child.id}
    )
  end

  defp inbox_terminal(%{state: state, cursor: cursor} = item)
       when state in ~w(accepted cancelled) and cursor > 0 do
    Repo.one(
      from e in Event,
        where:
          e.order_id == ^item.order_id and e.item_id == ^item.id and
            e.kind == ^state and e.seq <= ^cursor,
        select: e.kind
    )
  end

  defp inbox_terminal(_item), do: nil

  defp inbox_cursors(items),
    do: Enum.map(items, &%{item_id: &1.id, cursor: &1.cursor})
end
