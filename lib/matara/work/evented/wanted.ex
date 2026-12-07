defmodule Matara.Work.Evented.Wanted do
  @moduledoc """
  Decides what the platform wants of the runners of the Work Items of one Work
  Order after one event of the `work` partition, without reading or writing
  anything itself.

  The runner of an accepted or cancelled Work Item is wanted stopped. It is
  wanted idle, with a reason: `customer` while its Work Item is pushed back or
  in review, `budget` while its Work Item or a Work Item above it is paused,
  `held_<reason>` while its Runner is held, with the Hold's detail, and `ask`
  while it waits on an open Ask, with the Ask's id, the oldest one it waits on.
  Otherwise it is wanted running. These are tried in that order, as
  `Matara.Work.Wanted` tries them. `since` moves to the time of the event when
  what is wanted, or the Hold, changes. `run` is the Run the Runner decided on.

  `receive_event/3` takes the event, `at`, the time it was recorded, and the
  rows of the Work Order's Work Items before the event, by id, each with
  `waited_ask_ids`, the open Asks it waits on, oldest first. It returns the
  rows as they are after the event.
  """

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    AskClosed,
    RunnerHeld,
    RunnerRetried,
    RunnerRunDecided,
    WorkItemCreated
  }

  @final_states [:accepted, :cancelled]
  @customer_states [:pushed_back, :in_review]

  def receive_event(event, at, rows) do
    after_event = event |> apply_event(rows) |> mark_paused_above()
    Map.new(after_event, fn {id, row} -> {id, want(row, rows[id], at)} end)
  end

  def decide(%{state: state}) when state in @final_states, do: {"stopped", nil, nil, nil}
  def decide(%{state: state}) when state in @customer_states, do: {"idle", nil, "customer", nil}
  def decide(%{state: :paused}), do: {"idle", nil, "budget", nil}
  def decide(%{paused_above: true}), do: {"idle", nil, "budget", nil}

  def decide(%{hold: hold, hold_detail: detail}) when not is_nil(hold),
    do: {"idle", nil, "held_#{hold}", detail}

  def decide(%{waited_ask_ids: []}), do: {"running", nil, nil, nil}

  def decide(%{waited_ask_ids: [ask_id | _]}), do: {"idle", ask_id, "ask", nil}

  defp apply_event(%WorkItemCreated{} = event, rows) do
    Map.put(rows, event.work_item_id, %{
      id: event.work_item_id,
      work_order_id: event.work_order_id,
      parent_id: event.parent_id,
      state: event.state,
      paused_above: false,
      hold: nil,
      hold_detail: nil,
      run: 0,
      waited_ask_ids: []
    })
  end

  defp apply_event(%AskAsked{wait: true} = event, rows),
    do:
      update(
        rows,
        event.asking_work_item_id,
        &%{&1 | waited_ask_ids: &1.waited_ask_ids ++ [event.ask_id]}
      )

  defp apply_event(%type{ask_id: ask_id}, rows) when type in [AskAnswered, AskClosed],
    do:
      Map.new(rows, fn {id, row} ->
        {id, %{row | waited_ask_ids: row.waited_ask_ids -- [ask_id]}}
      end)

  defp apply_event(%RunnerHeld{} = event, rows),
    do: update(rows, event.work_item_id, &%{&1 | hold: event.reason, hold_detail: event.detail})

  defp apply_event(%RunnerRetried{} = event, rows),
    do: update(rows, event.work_item_id, &%{&1 | hold: nil, hold_detail: nil})

  defp apply_event(%RunnerRunDecided{} = event, rows),
    do: update(rows, event.work_item_id, &%{&1 | run: max(&1.run, event.run)})

  defp apply_event(%{work_item_id: id, state: state}, rows) when not is_nil(state),
    do: update(rows, id, &%{&1 | state: state})

  defp apply_event(_event, rows), do: rows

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
    {value, ask_id, reason, detail} = wanted = decide(row)

    changed? =
      is_nil(before) or wanted != {before.value, before.ask_id, before.reason, before.detail} or
        before.hold != row.hold

    Map.merge(row, %{
      value: value,
      ask_id: ask_id,
      reason: reason,
      detail: detail,
      since: if(changed?, do: at, else: before.since)
    })
  end
end
