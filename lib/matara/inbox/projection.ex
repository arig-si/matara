defmodule Matara.Inbox.Projection do
  @moduledoc false

  alias Matara.History

  defstruct [
    :item_id,
    :station_id,
    :state,
    :terminal,
    cursor: 0,
    seq: 0,
    held: MapSet.new(),
    entries: :queue.new(),
    pending: 0
  ]

  def new(item, terminal, held) do
    %__MODULE__{
      item_id: item.id,
      station_id: item.station_id,
      state: item.state,
      terminal: terminal,
      cursor: item.cursor,
      seq: item.cursor,
      held: MapSet.new(held)
    }
  end

  def apply_event(inbox, {event, parent_id}) do
    inbox = %{inbox | seq: event.seq}

    cond do
      event.item_id == inbox.item_id and event.kind == "cursor_moved" ->
        move_cursor(inbox, event.detail["to"])

      inbox.terminal ->
        inbox

      event.item_id == inbox.item_id ->
        inbox
        |> update_state(event)
        |> receive_event(event, :mine)

      parent_id == inbox.item_id ->
        receive_event(inbox, event, :child)

      true ->
        inbox
    end
  end

  defp update_state(inbox, %{kind: kind}) when kind in ["accepted", "cancelled"],
    do: %{inbox | state: kind, terminal: kind}

  defp update_state(inbox, %{to_state: nil}), do: inbox
  defp update_state(inbox, %{to_state: state}), do: %{inbox | state: state}

  defp receive_event(inbox, %{kind: kind} = event, _relationship)
       when kind in ~w(question_asked question_answered) do
    if event.detail["target_item_id"] == inbox.item_id, do: enqueue(inbox, event), else: inbox
  end

  defp receive_event(inbox, %{kind: kind} = event, :mine)
       when kind in ~w(rejected budget_changed amended),
       do: enqueue(inbox, event)

  defp receive_event(inbox, %{kind: kind} = event, :child)
       when kind in ~w(returned pushed_back committed),
       do: enqueue(inbox, event)

  defp receive_event(inbox, %{kind: kind} = event, :child)
       when kind in ~w(retried amended rejected cancelled) do
    inbox = %{inbox | held: MapSet.delete(inbox.held, event.item_id)}
    if kind == "cancelled", do: enqueue(inbox, event), else: inbox
  end

  defp receive_event(inbox, %{kind: "wanted_changed"} = event, :child) do
    if History.inbox_hold_reason?(event.detail["reason"]) and
         not MapSet.member?(inbox.held, event.item_id) do
      enqueue(%{inbox | held: MapSet.put(inbox.held, event.item_id)}, event)
    else
      inbox
    end
  end

  defp receive_event(inbox, _event, _relationship), do: inbox

  defp enqueue(inbox, %{seq: seq}) when seq <= inbox.cursor, do: inbox

  defp enqueue(inbox, event) do
    %{inbox | entries: :queue.in(event, inbox.entries), pending: inbox.pending + 1}
  end

  defp move_cursor(inbox, cursor) when is_integer(cursor) and cursor > inbox.cursor do
    case :queue.peek(inbox.entries) do
      {:value, %{seq: seq}} when seq <= cursor ->
        move_cursor(
          %{inbox | entries: :queue.drop(inbox.entries), pending: inbox.pending - 1},
          cursor
        )

      _ ->
        %{inbox | cursor: cursor}
    end
  end

  defp move_cursor(inbox, _cursor), do: inbox

  def by_supplier?(%{actor: %{"kind" => "runner", "id" => id}}, station), do: id == station
  def by_supplier?(_event, _station), do: false
end
