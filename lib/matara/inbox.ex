defmodule Matara.Inbox do
  @moduledoc "Runner inboxes derived from committed Work Order History."

  alias Matara.{Accounts, History}
  alias Matara.Accounts.Scope
  alias Matara.Inbox.{Projection, Wording}
  alias Matara.Work.{Access, Item, Transaction}

  @doc "Counts unread entries for an already-authorized Work Item."
  def pending(%Item{} = item) do
    pending_by_item([item])[item.id]
  end

  @doc false
  def pending_by_item([]), do: %{}

  def pending_by_item([%{order_id: order_id} | _] = items) do
    items
    |> Enum.uniq_by(& &1.id)
    |> snapshots(order_id)
    |> Map.new(fn {id, inbox} -> {id, inbox.pending} end)
  end

  @doc """
  Reads up to 100 unread entries for the runner's item, oldest first.
  The order lock serializes reads with History writes and cursor changes. The returned
  pending count is the number left unread, including these entries during a budget pause.
  """
  def read_and_mark(scope, item_id) do
    Transaction.item(scope, item_id, "cursor_moved", fn scope, order, item ->
      with :ok <- Access.supplier(scope, item) do
        inbox = snapshot(item)

        entries =
          inbox.entries
          |> Stream.unfold(fn queue ->
            case :queue.out(queue) do
              {{:value, event}, rest} -> {Wording.entry(event, item.station_id), rest}
              {:empty, _} -> nil
            end
          end)
          |> Enum.take(100)

        result = %{
          entries: entries,
          pending: inbox.pending - length(entries),
          text: Wording.batch(entries)
        }

        acknowledge(order, item, List.last(entries), inbox.pending, result)
      end
    end)
  end

  defp acknowledge(order, %{state: "paused"}, _last, pending, result) do
    text =
      result.text <>
        "\nThe inbox cursor stays in place while your Work Item is paused for budget."

    {:ok, order, %{result | pending: pending, text: text}, [], %{}}
  end

  defp acknowledge(order, _item, nil, _pending, result), do: {:ok, order, result, [], %{}}

  defp acknowledge(order, item, %{seq: seq}, _pending, result) do
    detail = %{from: item.cursor, to: seq}

    {:ok, order, _item, changed, detail} =
      Transaction.update_item(order, item, %{item | cursor: seq}, detail)

    {:ok, order, result, changed, detail}
  end

  @doc false
  def subscribe(scope, item_id) do
    with {:ok, item} <- authorize(scope, item_id),
         :ok <- History.subscribe(scope, item.order_id),
         :ok <- Accounts.subscribe_token(scope.token_id) do
      {:ok, item.order_id}
    end
  end

  @doc false
  def unsubscribe(scope, order_id) do
    History.unsubscribe(order_id)
    Accounts.unsubscribe_token(scope.token_id)
  end

  @doc false
  def wake_snapshot(scope, item_id) do
    with {:ok, item} <- authorize(scope, item_id),
         inbox = snapshot(item),
         {:ok, _item} <- authorize(scope, item_id) do
      {:ok, inbox, wake_frames(nil, 0, inbox)}
    end
  end

  @doc false
  def wake_changes(scope, order_id, inbox) do
    with {:ok, item} <- authorize(scope, inbox.item_id),
         events = History.inbox_events(order_id, [%{item | cursor: inbox.seq}]),
         {:ok, _item} <- authorize(scope, inbox.item_id) do
      {frames, inbox} =
        Enum.flat_map_reduce(events, inbox, fn {_id, event}, before ->
          after_event = Projection.apply_event(before, event)

          frames =
            if before.terminal,
              do: [],
              else: wake_frames(before.state, before.pending, after_event)

          {frames, after_event}
        end)

      {:ok, inbox, frames}
    end
  end

  defp authorize(%Scope{kind: :runner} = scope, item_id) do
    with {:ok, scope} <- Access.refresh(scope),
         {:ok, item} <- Access.item(scope, item_id),
         :ok <- Access.supplier(scope, item) do
      {:ok, item}
    end
  end

  defp authorize(_scope, _item_id), do: {:error, :forbidden}

  defp snapshot(item), do: Map.fetch!(snapshots([item], item.order_id), item.id)

  defp snapshots(items, order_id) do
    held_children =
      items
      |> Enum.reject(&(&1.cursor == 0))
      |> case do
        [] ->
          %{}

        with_cursor ->
          order_id
          |> History.inbox_held_children(with_cursor)
          |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      end

    inboxes =
      Map.new(items, fn item ->
        {item.id,
         Projection.new(item, History.inbox_terminal(item), Map.get(held_children, item.id, []))}
      end)

    order_id
    |> History.inbox_events(items)
    |> Enum.reduce(inboxes, fn {id, event}, inboxes ->
      Map.update!(inboxes, id, &Projection.apply_event(&1, event))
    end)
  end

  defp wake_frames(old_state, old_pending, inbox) do
    state = for true <- [old_state != inbox.state], do: {"state", %{state: inbox.state}}

    pending =
      for true <- [old_pending != inbox.pending and inbox.pending > 0],
          do: {"inbox", %{pending: inbox.pending}}

    terminal =
      for true <- [inbox.terminal != nil and old_state != inbox.terminal],
          do: {inbox.terminal, %{state: inbox.terminal}}

    state ++ pending ++ terminal
  end
end
