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
    after_event = event |> apply_event(rows) |> mark_paused_above() |> mark_order_ended()
    Map.new(after_event, fn {id, row} -> {id, want(row, rows[id], at)} end)
  end

  def decide(%{state: state}) when state in @ended_states, do: {"stopped", nil, nil}
  def decide(%{order_ended: true}), do: {"stopped", nil, nil}
  def decide(%{state: state}) when state in @customer_states, do: {"idle", nil, "customer"}
  def decide(%{state: :paused}), do: {"idle", nil, "budget"}
  def decide(%{paused_above: true}), do: {"idle", nil, "budget"}

  def decide(%{waited_ask_ids: []}), do: {"running", nil, nil}

  def decide(%{waited_ask_ids: [ask_id | _]}), do: {"idle", ask_id, "ask"}

  defp apply_event(%WorkItemCreated{} = event, rows) do
    Map.put(rows, event.work_item_id, %{
      id: event.work_item_id,
      work_order_id: event.work_order_id,
      parent_id: event.parent_id,
      state: event.state,
      paused_above: false,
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

  defp mark_order_ended(rows) do
    ended? =
      Enum.any?(rows, fn {_id, row} -> is_nil(row.parent_id) and row.state in @ended_states end)

    Map.new(rows, fn {id, row} -> {id, Map.put(row, :order_ended, ended?)} end)
  end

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
