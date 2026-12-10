defmodule Matara.Work.Wanted do
  @moduledoc false

  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.RunnerHeld
  alias Matara.Work.Events.RunnerRetried
  alias Matara.Work.Events.RunnerRunDecided
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.WorkItemState

  @ended_states WorkItemState.ended()
  @customer_states [:pushed_back, :in_review]

  def receive_event(event, at, rows) do
    after_event = event |> apply_event(rows) |> mark_paused_above()
    Map.new(after_event, fn {id, row} -> {id, want(row, rows[id], at)} end)
  end

  def decide(%{state: state}) when state in @ended_states, do: {"stopped", nil, nil, nil}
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
