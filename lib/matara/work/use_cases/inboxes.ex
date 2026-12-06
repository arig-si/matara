defmodule Matara.Work.UseCases.Inboxes do
  import Matara.Work.Item, only: [is_supplier: 2]

  alias Matara.Access.{Scope, Tokens}
  alias Matara.Work.{History, Inbox, InboxWording, Queries, Transaction}
  alias Matara.Work.UseCases.Events

  def read_and_mark(scope, item_id) do
    Transaction.run_on_item(scope, item_id, "cursor_moved", fn
      scope, order, item when is_supplier(scope, item) ->
        inbox = Queries.Inboxes.snapshot(item)

        entries =
          inbox.entries
          |> Stream.unfold(fn queue ->
            case :queue.out(queue) do
              {{:value, event}, rest} -> {InboxWording.entry(event, item.station_id), rest}
              {:empty, _} -> nil
            end
          end)
          |> Enum.take(100)

        result = %{
          entries: entries,
          pending: inbox.pending - length(entries),
          text: InboxWording.batch(entries)
        }

        acknowledge(order, item, List.last(entries), inbox.pending, result)

      _scope, _order, _item ->
        {:error, :forbidden}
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

  def subscribe(scope, item_id) do
    with {:ok, item} <- authorize(scope, item_id),
         :ok <- Events.subscribe(scope, item.order_id),
         :ok <- Tokens.subscribe(scope.token_id) do
      {:ok, item.order_id}
    end
  end

  def unsubscribe(scope, order_id) do
    History.unsubscribe(order_id)
    Tokens.unsubscribe(scope.token_id)
  end

  def wake_snapshot(scope, item_id) do
    with {:ok, item} <- authorize(scope, item_id),
         inbox = Queries.Inboxes.snapshot(item),
         {:ok, _item} <- authorize(scope, item_id) do
      {:ok, inbox, wake_frames(nil, 0, inbox)}
    end
  end

  def wake_changes(scope, order_id, inbox) do
    with {:ok, item} <- authorize(scope, inbox.item_id),
         events = Queries.Inboxes.inbox_events(order_id, [%{item | cursor: inbox.seq}]),
         {:ok, _item} <- authorize(scope, inbox.item_id) do
      {frames, inbox} =
        Enum.flat_map_reduce(events, inbox, fn {_id, event}, before ->
          after_event = Inbox.apply_event(before, event)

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
    case Queries.Items.fetch_visible_item(scope, item_id) do
      {:ok, item} when is_supplier(scope, item) -> {:ok, item}
      {:ok, _item} -> {:error, :forbidden}
      error -> error
    end
  end

  defp authorize(_scope, _item_id), do: {:error, :forbidden}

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
