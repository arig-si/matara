defmodule MataraWeb.Work.WorkOrderLive.Data.Phase do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.Blocked
  alias MataraWeb.Work.WorkOrderLive.Data.PushedBack
  alias MataraWeb.Work.WorkOrderLive.Data.Stage
  alias MataraWeb.Work.WorkOrderLive.Data.Stops
  alias MataraWeb.Work.WorkOrderLive.Format

  def build(%{order: order, items: items} = source, now) do
    root = Enum.find(items, &(&1.id == order.root_item_id))
    root_stretches = Map.fetch!(source.stretches, root.id)

    case root_stretches.ended_at do
      nil -> running(root, source, since(root_stretches, source, now))
      ended_at -> ended(root, ended_at)
    end
  end

  defp since(stretches, source, now) do
    at =
      Enum.find_value(stretches.states, &(is_nil(&1.to) && &1.from)) || hd(source.events).at

    Format.duration(max(DateTime.diff(now, at, :second), 0))
  end

  defp ended(%{state: "cancelled"}, at),
    do: %{
      state: "cancelled",
      label: "Cancelled",
      detail: nil,
      duration: nil,
      at: Format.stamp(at),
      step: nil,
      steps: nil,
      next: nil
    }

  defp ended(_root, at),
    do: %{
      state: "accepted",
      label: "Accepted",
      detail: nil,
      duration: nil,
      at: Format.stamp(at),
      step: 5,
      steps: 5,
      next: nil
    }

  defp running(%{state: "pushed_back"}, source, duration),
    do:
      phase(source, "pushed_back", "Pushed back", round_note(PushedBack.open(source)), duration,
        step: 2,
        steps: 6,
        next: "Committed"
      )

  defp running(%{state: "in_review"}, source, duration),
    do:
      phase(source, "in_review", "Delivered", "waiting for your review", duration,
        step: 4,
        next: "Accepted"
      )

  defp running(%{state: "paused"}, source, duration),
    do: phase(source, "paused", "Paused", "out of budget", duration, step: 3, next: "In work")

  defp running(%{state: "in_work"} = root, source, duration),
    do:
      phase(source, "in_work", "In work", attempt_note(root), duration,
        step: 3,
        next: "Delivered"
      )

  defp running(root, source, duration) do
    if Stage.of(source) == :submitted do
      note = "waiting for the #{Map.get(source.station_names, root.station_id)} to commit"
      phase(source, "in_handoff", "Submitted", note, duration, step: 1, next: "Committed")
    else
      phase(source, "in_handoff", "Committed", nil, duration, step: 2, next: "In work")
    end
  end

  defp phase(source, state, label, note, duration, opts) do
    %{
      state: state,
      label: label,
      detail: detail(note, source),
      duration: duration,
      at: nil,
      step: Keyword.fetch!(opts, :step),
      steps: Keyword.get(opts, :steps, 5),
      next: Keyword.fetch!(opts, :next)
    }
  end

  defp detail(note, source) do
    [note, asks(blocking_asks(source)), blocked(Blocked.blocked_items(source))]
    |> Enum.reject(&is_nil/1)
    |> case do
      [] -> nil
      [first | rest] -> Enum.join([capitalize(first) | rest], " · ")
    end
  end

  defp capitalize(text) do
    {first, rest} = String.split_at(text, 1)
    String.upcase(first) <> rest
  end

  defp blocking_asks(source) do
    stops = Stops.of_customer_asks(source)
    Enum.filter(source.open_customer_asks, &stops[&1.id])
  end

  defp asks([]), do: nil
  defp asks([_]), do: "1 Ask waiting for your answer"
  defp asks(asks), do: "#{length(asks)} Asks waiting for your answer"

  defp blocked([]), do: nil
  defp blocked([_]), do: "1 Work Item blocked"
  defp blocked(items), do: "#{length(items)} Work Items blocked"

  defp round_note(nil), do: "waiting for your amendment"

  defp round_note(round),
    do: "round #{round.round} of #{round.rounds}, waiting for your amendment"

  defp attempt_note(%{attempt: 2}), do: "second attempt"
  defp attempt_note(%{attempt: 3}), do: "third attempt"
  defp attempt_note(%{attempt: attempt}) when attempt > 3, do: "attempt #{attempt}"
  defp attempt_note(_root), do: nil
end
