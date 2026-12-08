defmodule MataraWeb.Work.WorkOrderLive.Data.StateLine do
  @moduledoc false

  alias MataraWeb.Work.WorkOrderLive.Data.{PushedBack, Stage}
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
      note: nil,
      duration: nil,
      at: Format.stamp(at),
      next: nil
    }

  defp ended(_root, at),
    do: %{
      state: "accepted",
      label: "Accepted",
      note: nil,
      duration: nil,
      at: Format.stamp(at),
      next: nil
    }

  defp running(%{state: "pushed_back"}, source, duration) do
    state_line(
      "pushed_back",
      "Pushed back",
      round_note(PushedBack.open(source)),
      duration,
      "Committed"
    )
  end

  defp running(%{state: "in_review"}, _source, duration),
    do: state_line("in_review", "Delivered", "waiting for your review", duration, "Accepted")

  defp running(%{state: "paused"}, _source, duration),
    do: state_line("paused", "Paused", "out of budget", duration, "In work")

  defp running(%{state: "in_work"} = root, _source, duration),
    do: state_line("in_work", "In work", attempt_note(root), duration, "Delivered")

  defp running(root, source, duration) do
    label =
      if Stage.of(source) == :submitted,
        do: "Waiting for the #{Map.get(source.station_names, root.station_id)} to commit",
        else: "Committed"

    state_line("in_handoff", label, nil, duration, "In work")
  end

  defp state_line(state, label, note, duration, next),
    do: %{state: state, label: label, note: note, duration: duration, at: nil, next: next}

  defp round_note(nil), do: "waiting for your amendment"

  defp round_note(round),
    do: "round #{round.round} of #{round.rounds}, waiting for your amendment"

  defp attempt_note(%{attempt: 2}), do: "second attempt"
  defp attempt_note(%{attempt: 3}), do: "third attempt"
  defp attempt_note(%{attempt: attempt}) when attempt > 3, do: "attempt #{attempt}"
  defp attempt_note(_root), do: nil
end
