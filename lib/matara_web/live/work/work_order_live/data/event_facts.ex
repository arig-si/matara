defmodule MataraWeb.Work.WorkOrderLive.Data.EventFacts do
  @moduledoc false

  @final ~w(accepted cancelled)

  def stretches(events) do
    events
    |> Enum.sort_by(& &1.seq)
    |> Enum.group_by(& &1.work_item_id)
    |> Map.new(fn {id, events} -> {id, work_item_stretches(events)} end)
  end

  def ask_log(events) do
    Enum.reduce(events, %{}, fn
      %{kind: "ask_asked", detail: %{"ask_id" => id}} = event, log ->
        Map.update(
          log,
          id,
          %{asked_at: event.at, asked_by: event.actor["name"], closed_at: nil, closed_by: nil},
          &%{&1 | asked_at: event.at, asked_by: event.actor["name"]}
        )

      %{kind: kind, detail: %{"ask_id" => id}} = event, log
      when kind in ["ask_answered", "ask_closed"] ->
        Map.update(
          log,
          id,
          %{asked_at: nil, asked_by: nil, closed_at: event.at, closed_by: event.actor["name"]},
          &if(&1.closed_at,
            do: &1,
            else: %{&1 | closed_at: event.at, closed_by: event.actor["name"]}
          )
        )

      _event, log ->
        log
    end)
  end

  def ask_stops(events) do
    for %{kind: "wanted_changed", detail: %{"ask_id" => ask_id, "new" => "idle"}} = event <-
          events,
        is_binary(ask_id),
        into: %{},
        do: {ask_id, event.work_item_id}
  end

  def holds(events) do
    events
    |> Enum.sort_by(& &1.seq)
    |> Enum.filter(&(&1.kind == "wanted_changed"))
    |> Enum.reduce(%{}, fn event, acc ->
      Map.update(acc, event.work_item_id, hold_step([], event), &hold_step(&1, event))
    end)
    |> Map.new(fn {id, stretches} -> {id, Enum.reverse(stretches)} end)
  end

  defp hold_step(stretches, %{at: at, detail: detail}) do
    kind = hold_kind(detail["reason"])

    case {stretches, kind} do
      {[%{kind: open, to: nil} | _], new} when open == new ->
        stretches

      {[%{to: nil} = open | rest], _} ->
        hold_step([%{open | to: at} | rest], %{at: at, detail: detail})

      {_, nil} ->
        stretches

      {_, kind} ->
        [%{kind: kind, from: at, to: nil, detail: detail["reason_text"]} | stretches]
    end
  end

  defp hold_kind("held_" <> kind), do: kind
  defp hold_kind(_reason), do: nil

  def deliveries(events, root_id) do
    events
    |> Enum.filter(&(&1.work_item_id == root_id and &1.kind in ~w(returned rejected accepted)))
    |> Enum.sort_by(& &1.seq)
    |> Enum.reduce([], &delivery_step/2)
    |> Enum.reverse()
  end

  defp delivery_step(%{kind: "returned"} = event, acc) do
    [
      %{attempt: length(acc) + 1, at: event.at, result: event.detail["result"], decision: nil}
      | acc
    ]
  end

  defp delivery_step(%{kind: kind} = event, [delivery | rest]) do
    decision = %{
      kind: if(kind == "rejected", do: :rejected, else: :accepted),
      at: event.at,
      by: event.actor["name"],
      reason: event.detail["reason"]
    }

    [%{delivery | decision: decision} | rest]
  end

  defp delivery_step(_event, acc), do: acc

  def push_backs(events, root_id) do
    events
    |> Enum.filter(&(&1.work_item_id == root_id and &1.kind in ~w(pushed_back amended)))
    |> Enum.sort_by(& &1.seq)
    |> Enum.reduce([], &push_back_step/2)
    |> Enum.reverse()
  end

  defp push_back_step(%{kind: "pushed_back"} = event, acc) do
    [
      %{
        round: event.detail["round"],
        rounds: event.detail["rounds"],
        at: event.at,
        by: event.actor["name"],
        text: event.detail["reasons"],
        reply: nil
      }
      | acc
    ]
  end

  defp push_back_step(%{kind: "amended"} = event, [%{reply: nil} = round | rest]) do
    reply = %{at: event.at, by: event.actor["name"], text: event.detail["reply"]}
    [%{round | reply: reply} | rest]
  end

  defp push_back_step(_event, acc), do: acc

  def send_backs(events) do
    events
    |> Enum.filter(&(&1.kind == "rejected"))
    |> Enum.sort_by(& &1.seq)
    |> Enum.group_by(& &1.work_item_id, fn event ->
      %{at: event.at, by: event.actor["name"], text: event.detail["reason"]}
    end)
  end

  defp work_item_stretches(events) do
    acc =
      Enum.reduce(
        events,
        %{
          state: nil,
          since: nil,
          states: [],
          working_since: nil,
          working: [],
          ended_at: nil,
          final: nil
        },
        &step/2
      )

    acc = close_state(acc, nil)
    acc = close_working(acc, nil)

    %{
      states: Enum.reverse(acc.states),
      working: Enum.reverse(acc.working),
      ended_at: acc.ended_at,
      final: acc.final
    }
  end

  defp step(event, acc), do: acc |> state_change(event) |> session_change(event)

  defp state_change(acc, %{to_state: nil}), do: acc
  defp state_change(%{state: state} = acc, %{to_state: state}), do: acc

  defp state_change(acc, %{to_state: to, at: at}) when to in @final do
    acc |> close_state(at) |> close_working(at) |> Map.merge(%{ended_at: at, final: to})
  end

  defp state_change(acc, %{to_state: to, at: at}),
    do: acc |> close_state(at) |> Map.merge(%{state: to, since: at})

  defp session_change(
         %{working_since: nil} = acc,
         %{kind: "session_changed", detail: %{"new" => "working"}, at: at}
       ),
       do: %{acc | working_since: at}

  defp session_change(acc, %{kind: "session_changed", detail: %{"new" => "working"}}), do: acc
  defp session_change(acc, %{kind: "session_changed", at: at}), do: close_working(acc, at)
  defp session_change(acc, _event), do: acc

  defp close_state(%{state: nil} = acc, _at), do: acc

  defp close_state(acc, at) do
    stretch = %{state: acc.state, from: acc.since, to: at}
    %{acc | states: [stretch | acc.states], state: nil, since: nil}
  end

  defp close_working(%{working_since: nil} = acc, _at), do: acc

  defp close_working(acc, at) do
    stretch = %{from: acc.working_since, to: at}
    %{acc | working: [stretch | acc.working], working_since: nil}
  end
end
