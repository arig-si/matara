defmodule Matara.Work.Inbox do
  @moduledoc false

  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.RunnerHeld
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended()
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
          user_or(event.answered_by_user_id, ask.asked_station_id)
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

  defp own(item, _event) when is_nil(item) or item.state in @ended_states, do: []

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

  defp entry(item, _event, _actor) when is_nil(item) or item.state in @ended_states, do: []

  defp entry(item, event, actor),
    do: [{:entry, item.id, %{event: event, actor: actor, from_state: item.state}}]

  defp lookup(_lookup, _kind, nil), do: nil
  defp lookup(lookup, kind, id), do: lookup.({kind, id})

  defp own_actor(item, %WorkItemAmended{} = event),
    do: user_or(event.amended_by_user_id, item.customer_station_id)

  defp own_actor(item, %WorkItemBudgetChanged{} = event),
    do: user_or(event.changed_by_user_id, item.customer_station_id)

  defp own_actor(item, %WorkItemRejected{} = event),
    do: user_or(event.rejected_by_user_id, item.customer_station_id)

  defp child_actor(%WorkItemCancelled{cancelled_by_user_id: nil}, _station_id), do: :you
  defp child_actor(%WorkItemCancelled{cancelled_by_user_id: id}, _station_id), do: {:user, id}
  defp child_actor(_event, station_id), do: {:station, station_id}

  defp user_or(nil, nil), do: nil
  defp user_or(nil, station_id), do: {:station, station_id}
  defp user_or(user_id, _station_id), do: {:user, user_id}
end
