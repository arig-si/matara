defmodule Matara.Work.Evented.Wanted do
  @moduledoc """
  Decides what one event of the `work` partition changes in what the platform
  wants of the runners of Work Items, without reading or writing anything
  itself.

  The runner of an accepted or cancelled Work Item is wanted stopped. It is
  wanted idle, with a reason: `customer` while its Work Item is pushed back or
  in review, `budget` while its Work Item or a Work Item above it is paused,
  `held_<reason>` while its Runner is held, with the Hold's detail, and `ask`
  while it waits on an open Ask, with the Ask's id, the oldest one it waits on.
  Otherwise it is wanted running. These are tried in that order, as
  `Matara.Work.Wanted` tries them. `since` moves to the time of the event when
  what is wanted, or the Hold, changes. `run` is the Run the Runner decided on.

  `receive_event/3` takes the event, `at`, the time it was recorded, and
  `lookup`, a function that returns what is known before the event:
  `lookup.({:work_item, id})` the row of a Work Item, as `{:open, row}` wrote
  it, with `waited_ask_ids`, the open Asks it waits on, oldest first, or `nil`,
  `lookup.({:children, id})` the rows of a Work Item's children, in the same
  shape, and `lookup.({:ask, id})` an Ask it waits on, `%{id: id,
  work_item_id: id}`, or `nil`. It returns the changes, in order:

    * `{:wait, ask}`, an Ask a Work Item now waits on
    * `{:unwait, ask_id}`, an Ask answered or closed
    * `{:open, row}`, a new Work Item's row
    * `{:set, work_item_id, fields}`, the fields of a row that changed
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
  @stored [
    :state,
    :paused_above,
    :hold,
    :hold_detail,
    :run,
    :value,
    :ask_id,
    :reason,
    :detail,
    :since
  ]

  def receive_event(event, at, lookup) do
    acc = touch(event, %{lookup: lookup, rows: %{}, order: [], asks: []})

    Enum.reverse(acc.asks) ++
      Enum.flat_map(Enum.reverse(acc.order), &write(acc.rows[&1], at))
  end

  def decide(%{state: state}) when state in @final_states, do: {"stopped", nil, nil, nil}
  def decide(%{state: state}) when state in @customer_states, do: {"idle", nil, "customer", nil}
  def decide(%{state: :paused}), do: {"idle", nil, "budget", nil}
  def decide(%{paused_above: true}), do: {"idle", nil, "budget", nil}

  def decide(%{hold: hold, hold_detail: detail}) when not is_nil(hold),
    do: {"idle", nil, "held_#{hold}", detail}

  def decide(%{waited_ask_ids: []}), do: {"running", nil, nil, nil}

  def decide(%{waited_ask_ids: [ask_id | _]}), do: {"idle", ask_id, "ask", nil}

  defp touch(%WorkItemCreated{} = event, acc) do
    row = %{
      id: event.work_item_id,
      work_order_id: event.work_order_id,
      parent_id: event.parent_id,
      state: event.state,
      paused_above: pauses_below?(get(acc, event.parent_id)),
      hold: nil,
      hold_detail: nil,
      run: 0,
      waited_ask_ids: []
    }

    put(acc, nil, row)
  end

  defp touch(%AskAsked{wait: true, asking_work_item_id: id} = event, acc) when not is_nil(id) do
    %{acc | asks: [{:wait, %{id: event.ask_id, work_item_id: id}} | acc.asks]}
    |> update(id, &%{&1 | waited_ask_ids: &1.waited_ask_ids ++ [event.ask_id]})
  end

  defp touch(%type{ask_id: ask_id}, acc) when type in [AskAnswered, AskClosed] do
    case acc.lookup.({:ask, ask_id}) do
      nil ->
        acc

      ask ->
        %{acc | asks: [{:unwait, ask_id} | acc.asks]}
        |> update(ask.work_item_id, &%{&1 | waited_ask_ids: &1.waited_ask_ids -- [ask_id]})
    end
  end

  defp touch(%RunnerHeld{} = event, acc),
    do: update(acc, event.work_item_id, &%{&1 | hold: event.reason, hold_detail: event.detail})

  defp touch(%RunnerRetried{} = event, acc),
    do: update(acc, event.work_item_id, &%{&1 | hold: nil, hold_detail: nil})

  defp touch(%RunnerRunDecided{} = event, acc),
    do: update(acc, event.work_item_id, &%{&1 | run: max(&1.run, event.run)})

  defp touch(%{work_item_id: id, state: state}, acc) when not is_nil(state) do
    case get(acc, id) do
      nil ->
        acc

      row ->
        acc
        |> update(id, &%{&1 | state: state})
        |> then(&if row.state == :paused != (state == :paused), do: below(&1, id), else: &1)
    end
  end

  defp touch(_event, acc), do: acc

  defp below(acc, id) do
    paused = pauses_below?(get(acc, id))

    acc.lookup.({:children, id})
    |> Enum.map(&get(acc, &1.id))
    |> Enum.reject(&(&1.paused_above == paused))
    |> Enum.reduce(acc, fn child, acc ->
      acc |> update(child.id, &%{&1 | paused_above: paused}) |> below(child.id)
    end)
  end

  defp pauses_below?(nil), do: false
  defp pauses_below?(row), do: row.state == :paused or row.paused_above

  defp get(_acc, nil), do: nil

  defp get(acc, id) do
    case acc.rows do
      %{^id => %{after: row}} -> row
      _ -> acc.lookup.({:work_item, id})
    end
  end

  defp update(acc, id, fun) do
    case get(acc, id) do
      nil -> acc
      row -> put(acc, row, fun.(row))
    end
  end

  defp put(acc, before, %{id: id} = row) do
    case acc.rows do
      %{^id => touched} ->
        put_in(acc.rows[id], %{touched | after: row})

      _ ->
        %{
          acc
          | rows: Map.put(acc.rows, id, %{before: before, after: row}),
            order: [id | acc.order]
        }
    end
  end

  defp write(%{before: before, after: row}, at) do
    {value, ask_id, reason, detail} = wanted = decide(row)

    changed? =
      is_nil(before) or wanted != {before.value, before.ask_id, before.reason, before.detail} or
        before.hold != row.hold

    row =
      row
      |> Map.drop([:waited_ask_ids])
      |> Map.merge(%{
        value: value,
        ask_id: ask_id,
        reason: reason,
        detail: detail,
        since: if(changed?, do: at, else: before.since)
      })

    if is_nil(before) do
      [{:open, row}]
    else
      fields =
        for key <- @stored, Map.get(before, key) != row[key], into: %{}, do: {key, row[key]}

      if fields == %{}, do: [], else: [{:set, row.id, fields}]
    end
  end
end
