defmodule Matara.Work.WorkOrder.Inbox do
  @moduledoc """
  The inbox of one Work Item, folded from its Work Order's events in stream
  order. Each event counts one version of the Work Order's stream, so an entry
  carries the version of the event it came from and the cursor is a version.

  An entry is an event the Work Item's runner has to know about: an Ask to it or
  an answer to its Ask, a rejection, budget change or amendment of its own Work
  Item, and a child Work Item's commit, push back, result or cancellation.
  Entries after a cursor move are the ones above the cursor. Once the Work Item
  is accepted or cancelled it receives no new entries.

  `read/2` takes the oldest entries and the `WorkItemCursorMoved` event that
  moves the cursor past them, unless the Work Item is paused. `frames/2` tells
  what changed between two inboxes, as wake frames: the state, the number of
  pending entries and the final state.
  """

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemCursorMoved,
    WorkItemPaused,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned,
    WorkItemSpendReported
  }

  alias Matara.Work.WorkOrder.WorkItem

  @own_changes [
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemPaused,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned,
    WorkItemSpendReported
  ]
  @own_entries [WorkItemAmended, WorkItemBudgetChanged, WorkItemRejected]
  @child_entries [WorkItemCommitted, WorkItemPushedBack, WorkItemReturned]
  @final_states [:accepted, :cancelled]

  @enforce_keys [:work_item_id]
  defstruct [
    :work_item_id,
    :item,
    version: 0,
    cursor: 0,
    children: %{},
    asks: %{},
    entries: :queue.new(),
    pending: 0
  ]

  def new(work_item_id), do: %__MODULE__{work_item_id: work_item_id}

  def apply_event(%__MODULE__{} = inbox, event),
    do: receive_event(%{inbox | version: inbox.version + 1}, event)

  def state(%__MODULE__{item: nil}), do: nil
  def state(%__MODULE__{item: item}), do: item.state

  def final?(inbox), do: state(inbox) in @final_states

  def entries(%__MODULE__{} = inbox), do: :queue.to_list(inbox.entries)

  def read(%__MODULE__{} = inbox, limit) do
    entries = inbox |> entries() |> Enum.take(limit)

    case {state(inbox), List.last(entries)} do
      {:paused, _last} ->
        {entries, inbox.pending, []}

      {_state, nil} ->
        {[], 0, []}

      {_state, last} ->
        {entries, inbox.pending - length(entries),
         [
           %WorkItemCursorMoved{
             work_item_id: inbox.work_item_id,
             work_order_id: inbox.item.work_order_id,
             from: inbox.cursor,
             to: last.version
           }
         ]}
    end
  end

  def frames(nil, %__MODULE__{} = inbox), do: frames(nil, 0, inbox)

  def frames(%__MODULE__{} = before, %__MODULE__{} = inbox) do
    if final?(before), do: [], else: frames(state(before), before.pending, inbox)
  end

  defp frames(old_state, old_pending, inbox) do
    state = state(inbox)

    state_frame = for true <- [old_state != state], do: {"state", %{state: name(state)}}

    pending_frame =
      for true <- [old_pending != inbox.pending and inbox.pending > 0],
          do: {"inbox", %{pending: inbox.pending}}

    final_frame =
      for true <- [state in @final_states and old_state != state],
          do: {name(state), %{state: name(state)}}

    state_frame ++ pending_frame ++ final_frame
  end

  defp name(nil), do: nil
  defp name(state), do: Atom.to_string(state)

  defp receive_event(%{work_item_id: id} = inbox, %WorkItemCursorMoved{work_item_id: id} = event),
    do: move_cursor(inbox, event.to)

  defp receive_event(%{work_item_id: id} = inbox, %WorkItemCreated{work_item_id: id} = event),
    do: %{inbox | item: WorkItem.apply_event(%WorkItem{}, event)}

  defp receive_event(%{work_item_id: id} = inbox, %WorkItemCreated{parent_id: id} = event),
    do: put_in(inbox.children[event.work_item_id], event.station_id)

  defp receive_event(inbox, event) do
    if final?(inbox), do: inbox, else: receive_open(inbox, event)
  end

  defp receive_open(%{work_item_id: id} = inbox, %AskAsked{asked_to_work_item_id: id} = event),
    do: enqueue(inbox, event, {:station, event.asking_station_id})

  defp receive_open(%{work_item_id: id} = inbox, %AskAsked{asking_work_item_id: id} = event),
    do: put_in(inbox.asks[event.ask_id], event)

  defp receive_open(inbox, %AskAnswered{} = event) do
    case Map.fetch(inbox.asks, event.ask_id) do
      {:ok, ask} -> enqueue(inbox, event, person_or(event.answered_by_user_id, ask.asked_to_id))
      :error -> inbox
    end
  end

  defp receive_open(%{work_item_id: id} = inbox, %type{work_item_id: id} = event)
       when type in @own_changes do
    from_state = state(inbox)
    inbox = %{inbox | item: WorkItem.apply_event(inbox.item, event)}

    if type in @own_entries,
      do: enqueue(inbox, event, own_actor(inbox, event), from_state),
      else: inbox
  end

  defp receive_open(inbox, %type{work_item_id: child_id} = event)
       when type in @child_entries or type == WorkItemCancelled do
    case inbox.children do
      %{^child_id => station_id} -> enqueue(inbox, event, child_actor(event, station_id))
      _children -> inbox
    end
  end

  defp receive_open(inbox, _event), do: inbox

  defp own_actor(inbox, %WorkItemAmended{} = event),
    do: person_or(event.amended_by_user_id, inbox.item.customer_station_id)

  defp own_actor(inbox, %WorkItemBudgetChanged{} = event),
    do: person_or(event.changed_by_user_id, inbox.item.customer_station_id)

  defp own_actor(inbox, %WorkItemRejected{} = event),
    do: person_or(event.rejected_by_user_id, inbox.item.customer_station_id)

  defp child_actor(%WorkItemCancelled{cancelled_by_user_id: nil}, _station_id), do: :you
  defp child_actor(%WorkItemCancelled{cancelled_by_user_id: id}, _station_id), do: {:user, id}
  defp child_actor(_event, station_id), do: {:station, station_id}

  defp person_or(nil, nil), do: nil
  defp person_or(nil, station_id), do: {:station, station_id}
  defp person_or(user_id, _station_id), do: {:user, user_id}

  defp enqueue(inbox, event, actor, from_state \\ nil) do
    entry = %{version: inbox.version, event: event, actor: actor, from_state: from_state}
    %{inbox | entries: :queue.in(entry, inbox.entries), pending: inbox.pending + 1}
  end

  defp move_cursor(inbox, to) when to > inbox.cursor do
    case :queue.peek(inbox.entries) do
      {:value, %{version: version}} when version <= to ->
        move_cursor(
          %{inbox | entries: :queue.drop(inbox.entries), pending: inbox.pending - 1},
          to
        )

      _empty_or_newer ->
        %{inbox | cursor: to}
    end
  end

  defp move_cursor(inbox, _to), do: inbox
end
