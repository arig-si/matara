defmodule Matara.Work.Wanted do
  @moduledoc false

  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended()
  @customer_states [:pushed_back, :in_review]

  def receive_event(event, at, rows) do
    after_event = event |> apply_event(rows) |> mark_paused_above()
    Map.new(after_event, fn {id, row} -> {id, want(row, rows[id], at)} end)
  end

  def decide(%{state: state}) when state in @ended_states, do: {"stopped", nil, nil}

  def decide(%{state: state, paused_above: false, addressed_ask_ids: [_ | _]})
      when state in @customer_states, do: {"running", nil, nil}

  def decide(%{state: state}) when state in @customer_states, do: {"idle", nil, "customer"}
  def decide(%{state: :paused}), do: {"idle", nil, "budget"}
  def decide(%{paused_above: true}), do: {"idle", nil, "budget"}
  def decide(%{addressed_ask_ids: [_ | _]}), do: {"running", nil, nil}

  def decide(%{waited_ask_ids: []}), do: {"running", nil, nil}

  def decide(%{waited_ask_ids: [ask_id | _]}), do: {"idle", ask_id, "ask"}

  defp apply_event(%WorkItemCreated{} = event, rows) do
    Map.put(rows, event.work_item_id, %{
      id: event.work_item_id,
      work_order_id: event.work_order_id,
      parent_id: event.parent_id,
      state: event.state,
      paused_above: false,
      waited_ask_ids: [],
      addressed_ask_ids: []
    })
  end

  defp apply_event(%AskAsked{} = event, rows) do
    rows
    |> wait_on(event)
    |> address_to(event)
  end

  defp apply_event(%type{ask_id: ask_id}, rows) when type in [AskAnswered, AskClosed],
    do:
      Map.new(rows, fn {id, row} ->
        {id,
         %{
           row
           | waited_ask_ids: row.waited_ask_ids -- [ask_id],
             addressed_ask_ids: row.addressed_ask_ids -- [ask_id]
         }}
      end)

  defp apply_event(%{work_item_id: id, state: state}, rows) when not is_nil(state),
    do: update(rows, id, &%{&1 | state: state})

  defp apply_event(_event, rows), do: rows

  defp wait_on(rows, %{wait: true} = event),
    do:
      update(
        rows,
        event.asking_work_item_id,
        &%{&1 | waited_ask_ids: &1.waited_ask_ids ++ [event.ask_id]}
      )

  defp wait_on(rows, _event), do: rows

  defp address_to(rows, %{asked_to_work_item_id: nil}), do: rows

  defp address_to(rows, event),
    do:
      update(
        rows,
        event.asked_to_work_item_id,
        &%{&1 | addressed_ask_ids: &1.addressed_ask_ids ++ [event.ask_id]}
      )

  defp update(rows, id, fun) do
    case rows do
      %{^id => row} -> %{rows | id => fun.(row)}
      _ -> rows
    end
  end

  defp mark_paused_above(rows),
    do:
      Map.new(rows, fn {id, row} -> {id, %{row | paused_above: paused?(rows, row.parent_id)}} end)

  defp paused?(rows, id) do
    case rows do
      %{^id => parent} -> parent.state == :paused or paused?(rows, parent.parent_id)
      _ -> false
    end
  end

  defp want(row, before, at) do
    {value, ask_id, reason} = wanted = decide(row)

    changed? =
      is_nil(before) or wanted != {before.value, before.ask_id, before.reason}

    Map.merge(row, %{
      value: value,
      ask_id: ask_id,
      reason: reason,
      since: if(changed?, do: at, else: before.since)
    })
  end
end
