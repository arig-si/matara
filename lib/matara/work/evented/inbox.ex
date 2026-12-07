defmodule Matara.Work.Evented.Inbox do
  @moduledoc """
  Decides what one event of the `work` partition does to the inboxes of Work
  Items, without reading or writing anything itself.

  An entry is an event a Work Item's runner has to know about: an Ask to it or
  an answer to its Ask, a rejection, budget change or amendment of its own Work
  Item, and a child Work Item's commit, push back, result or cancellation. Once
  a Work Item is accepted or cancelled it receives no new entries.

  A Work Item also receives an entry when the Runner of a child is held because
  its session gave up, it kept crashing or its image is incompatible, as the
  inbox of `Matara.Work` has one. A Runner is held once until a retry releases
  it, so a retry is not an entry itself, but the next Hold after it is.

  `receive_event/2` takes the event and `lookup`, a function that returns what
  the inboxes knew before the event: `lookup.({:work_item, id})` a Work Item's
  inbox, with its `parent_id`, `station_id`, `customer_station_id` and `state`,
  and `lookup.({:ask, id})` an Ask, with its `asking_work_item_id` and
  `asked_station_id`. Either returns `nil` for what it does not know. It
  returns the changes, in order:

    * `{:open, inbox}`, a new Work Item's inbox
    * `{:ask, ask}`, an Ask to remember for its answer
    * `{:state, work_item_id, state}`, a Work Item's new state
    * `{:entry, work_item_id, entry}`, a new entry, with its `event`, its
      `actor`, `{:user, id}`, `{:station, id}` or `:you`, and `from_state`, the
      state of the Work Item before the event
  """

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    RunnerHeld,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned
  }

  @final_states [:accepted, :cancelled]
  @inbox_holds [:gave_up, :crashes, :image_incompatible]
  @own_entries [WorkItemAmended, WorkItemBudgetChanged, WorkItemRejected]
  @child_entries [WorkItemCommitted, WorkItemPushedBack, WorkItemReturned, WorkItemCancelled]

  def receive_event(%WorkItemCreated{} = event, _lookup) do
    [
      {:open,
       %{
         id: event.work_item_id,
         work_order_id: event.work_order_id,
         parent_id: event.parent_id,
         station_id: event.station_id,
         customer_station_id: event.customer_station_id,
         state: event.state
       }}
    ]
  end

  def receive_event(%AskAsked{} = event, lookup) do
    ask = %{
      id: event.ask_id,
      asking_work_item_id: event.asking_work_item_id,
      asked_station_id: if(event.asked_to_kind == :station, do: event.asked_to_id)
    }

    [{:ask, ask}] ++
      entry(
        lookup(lookup, :work_item, event.asked_to_work_item_id),
        event,
        {:station, event.asking_station_id}
      )
  end

  def receive_event(%AskAnswered{} = event, lookup) do
    case lookup(lookup, :ask, event.ask_id) do
      nil ->
        []

      ask ->
        entry(
          lookup(lookup, :work_item, ask.asking_work_item_id),
          event,
          person_or(event.answered_by_user_id, ask.asked_station_id)
        )
    end
  end

  def receive_event(%RunnerHeld{reason: reason} = event, lookup) when reason in @inbox_holds do
    case lookup(lookup, :work_item, event.work_item_id) do
      nil -> []
      item -> entry(lookup(lookup, :work_item, item.parent_id), event, nil)
    end
  end

  def receive_event(%type{} = event, lookup)
      when is_map_key(event, :state) or type in @own_entries do
    item = lookup(lookup, :work_item, event.work_item_id)
    own(item, event) ++ child(item, event, lookup)
  end

  def receive_event(_event, _lookup), do: []

  defp own(item, _event) when is_nil(item) or item.state in @final_states, do: []

  defp own(item, %type{} = event) do
    state = Map.get(event, :state, item.state)
    state_change = if state == item.state, do: [], else: [{:state, item.id, state}]

    entry =
      if type in @own_entries,
        do: entry(item, event, own_actor(item, event)),
        else: []

    entry ++ state_change
  end

  defp child(%{parent_id: parent_id, station_id: station_id}, %type{} = event, lookup)
       when type in @child_entries and not is_nil(parent_id),
       do: entry(lookup(lookup, :work_item, parent_id), event, child_actor(event, station_id))

  defp child(_item, _event, _lookup), do: []

  defp entry(item, _event, _actor) when is_nil(item) or item.state in @final_states, do: []

  defp entry(item, event, actor),
    do: [{:entry, item.id, %{event: event, actor: actor, from_state: item.state}}]

  defp lookup(_lookup, _kind, nil), do: nil
  defp lookup(lookup, kind, id), do: lookup.({kind, id})

  defp own_actor(item, %WorkItemAmended{} = event),
    do: person_or(event.amended_by_user_id, item.customer_station_id)

  defp own_actor(item, %WorkItemBudgetChanged{} = event),
    do: person_or(event.changed_by_user_id, item.customer_station_id)

  defp own_actor(item, %WorkItemRejected{} = event),
    do: person_or(event.rejected_by_user_id, item.customer_station_id)

  defp child_actor(%WorkItemCancelled{cancelled_by_user_id: nil}, _station_id), do: :you
  defp child_actor(%WorkItemCancelled{cancelled_by_user_id: id}, _station_id), do: {:user, id}
  defp child_actor(_event, station_id), do: {:station, station_id}

  defp person_or(nil, nil), do: nil
  defp person_or(nil, station_id), do: {:station, station_id}
  defp person_or(user_id, _station_id), do: {:user, user_id}
end
