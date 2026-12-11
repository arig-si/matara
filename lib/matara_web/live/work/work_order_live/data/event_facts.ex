defmodule MataraWeb.Work.WorkOrderLive.Data.EventFacts do
  @moduledoc false

  alias Matara.Work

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

  def blocks(events) do
    events
    |> Enum.sort_by(& &1.seq)
    |> Enum.reduce(%{}, fn event, acc ->
      Map.update(acc, event.work_item_id, block_step([], event), &block_step(&1, event))
    end)
    |> Map.new(fn {id, stretches} -> {id, Enum.reverse(stretches)} end)
  end

  defp block_step([%{to: nil} | _] = stretches, %{kind: "blocker_raised"}), do: stretches

  defp block_step(stretches, %{kind: "blocker_raised", at: at, detail: detail}),
    do: [%{kind: detail["reason"], from: at, to: nil, detail: detail["detail"]} | stretches]

  defp block_step([%{to: nil} = open | rest], %{kind: "blocker_cleared", at: at}),
    do: [%{open | to: at} | rest]

  defp block_step([%{to: nil} = open | rest] = stretches, %{to_state: to, at: at}) do
    if Work.work_item_ended?(%{state: to}),
      do: [%{open | to: at} | rest],
      else: stretches
  end

  defp block_step(stretches, _event), do: stretches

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
          ended_at: nil,
          ended_as: nil
        },
        &step/2
      )

    acc = close_state(acc, nil)

    %{
      states: Enum.reverse(acc.states),
      working: [],
      ended_at: acc.ended_at,
      ended_as: acc.ended_as
    }
  end

  defp step(event, acc), do: state_change(acc, event)

  defp state_change(acc, %{to_state: nil}), do: acc
  defp state_change(%{state: state} = acc, %{to_state: state}), do: acc

  defp state_change(acc, %{to_state: to, at: at}) do
    changes =
      if Work.work_item_ended?(%{state: to}),
        do: %{ended_at: at, ended_as: to},
        else: %{state: to, since: at}

    acc |> close_state(at) |> Map.merge(changes)
  end

  defp close_state(%{state: nil} = acc, _at), do: acc

  defp close_state(acc, at) do
    stretch = %{state: acc.state, from: acc.since, to: at}
    %{acc | states: [stretch | acc.states], state: nil, since: nil}
  end
end
