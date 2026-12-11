defmodule MataraWeb.Components.Molecules.Gantt.Scale do
  @moduledoc false

  @px_per_ms 20 / 60_000
  @band_width 72
  @min_gap to_timeout(minute: 10)
  @tick_every to_timeout(minute: 5)
  @tick_spacing 60
  @now_clearance round(90 / @px_per_ms)

  def build(%{started_at: started_at, work_items: work_items} = data) do
    t0 = ms(started_at)
    t1 = end_time(data[:now], last_time(work_items, t0))
    root_states = work_items |> List.first(%{}) |> Map.get(:states, [])

    active =
      work_items
      |> Enum.flat_map(&(active(&1, t1) ++ needs_you(&1, t1) ++ blocked(&1, t1)))
      |> merge()

    gaps =
      active
      |> boundaries(t0, t1)
      |> Enum.filter(fn {from, to} -> to - from >= @min_gap end)
      |> Enum.map(fn {from, to} -> {from, to, reason(root_states, div(from + to, 2))} end)

    segments = segments(gaps, t0, t1)

    %{
      segments: segments,
      width: segments |> List.last() |> then(&(&1.x + &1.w)),
      ticks: ticks(segments, data[:now] && t1),
      t0: t0,
      t1: t1,
      now_x: data[:now] && segments |> List.last() |> then(&(&1.x + &1.w))
    }
  end

  defp end_time(nil, last), do: last
  defp end_time(now, last), do: max(ms(now), last)

  def bars(scale, item) do
    from = ms(item.started_at)
    to = span_end(item, scale)
    work = active(item, scale.t1)
    needs = needs_you(item, scale.t1)

    %{
      shown?: work != [] or not is_nil(item.ended_at),
      span: range(scale, from, to),
      work: Enum.map(work, fn {f, t} -> range(scale, f, t) end),
      needs: Enum.map(needs, fn {f, t} -> range(scale, f, t) end),
      blocked: Enum.map(blocked(item, scale.t1), fn {f, t} -> range(scale, f, t) end)
    }
  end

  defp span_end(%{ended_at: %DateTime{} = ended_at}, _scale), do: ms(ended_at)

  defp span_end(%{paused_at: %DateTime{} = paused_at}, _scale), do: ms(paused_at)
  defp span_end(%{blocked_at: %DateTime{} = blocked_at}, _scale), do: ms(blocked_at)
  defp span_end(_item, scale), do: scale.t1

  defp range(scale, from, to) do
    left = x(scale, from)
    %{left: left, width: max(x(scale, to) - left, 0)}
  end

  defp x(%{segments: segments}, t) do
    segment = Enum.find(segments, &(t <= &1.to)) || List.last(segments)
    t = t |> max(segment.from) |> min(segment.to)

    case segment.kind do
      :span -> segment.x + (t - segment.from) * @px_per_ms
      :band -> segment.x + segment.w * (t - segment.from) / max(segment.to - segment.from, 1)
    end
  end

  defp last_time(work_items, t0) do
    work_items
    |> Enum.flat_map(fn item ->
      [item.ended_at | Enum.map(item.working, & &1.to)]
    end)
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&ms/1)
    |> Enum.max(fn -> t0 end)
  end

  defp active(item, t1) do
    working = Enum.map(item.working, &{ms(&1.from), if(&1.to, do: ms(&1.to), else: t1)})

    case Enum.filter(item.states, &(&1.state == "in_work")) do
      [] when item.states == [] ->
        working

      in_work ->
        for {wf, wt} <- working, s <- in_work, overlap = overlap(wf, wt, s, t1), do: overlap
    end
  end

  defp needs_you(item, t1),
    do: Enum.map(item.needs_you, fn {from, to} -> {ms(from), if(to, do: ms(to), else: t1)} end)

  defp blocked(item, t1),
    do:
      Enum.map(item.blocks, fn %{from: from, to: to} ->
        {ms(from), if(to, do: ms(to), else: t1)}
      end)

  defp overlap(wf, wt, state, t1) do
    from = max(wf, ms(state.from))
    to = min(wt, if(state.to, do: ms(state.to), else: t1))
    if to > from, do: {from, to}
  end

  defp merge(intervals) do
    intervals
    |> Enum.sort()
    |> Enum.reduce([], fn
      {f, t}, [{pf, pt} | rest] when f <= pt -> [{pf, max(pt, t)} | rest]
      interval, acc -> [interval | acc]
    end)
    |> Enum.reverse()
  end

  defp boundaries([], _t0, _t1), do: []

  defp boundaries(active, t0, t1) do
    points = [t0 | Enum.flat_map(active, &Tuple.to_list/1)] ++ [t1]
    points |> Enum.chunk_every(2) |> Enum.map(&List.to_tuple/1)
  end

  defp reason(states, at) do
    case Enum.find(states, &(ms(&1.from) <= at and at <= ((&1.to && ms(&1.to)) || at))) do
      %{state: "in_handoff"} -> "waiting for the Floor to commit"
      %{state: "paused"} -> "paused, out of budget"
      %{state: "in_review"} -> "delivered, waiting for you"
      _ -> "nothing running"
    end
  end

  defp segments(gaps, t0, t1) do
    {segments, cursor, x} =
      Enum.reduce(gaps, {[], t0, 0.0}, fn {from, to, reason}, {acc, cursor, x} ->
        {acc, x} = add_span(acc, cursor, from, x)
        band = %{kind: :band, from: from, to: to, x: x, w: @band_width, reason: reason}
        {[band | acc], to, x + @band_width}
      end)

    {segments, _x} = add_span(segments, cursor, t1, x)

    case segments do
      [] -> [%{kind: :span, from: t0, to: t1, x: 0.0, w: 0.0}]
      _ -> Enum.reverse(segments)
    end
  end

  defp add_span(acc, from, to, x) when to > from do
    w = (to - from) * @px_per_ms
    {[%{kind: :span, from: from, to: to, x: x, w: w} | acc], x + w}
  end

  defp add_span(acc, _from, _to, x), do: {acc, x}

  defp ticks(segments, now) do
    segments
    |> Enum.filter(&(&1.kind == :span))
    |> Enum.flat_map(&span_ticks/1)
    |> Enum.reject(&(now && now - &1.at < @now_clearance))
    |> Enum.map_reduce(nil, fn tick, previous ->
      day = tick.at |> DateTime.from_unix!(:millisecond) |> DateTime.to_date()
      {Map.put(tick, :new_day?, previous != nil and day != previous), day}
    end)
    |> elem(0)
  end

  defp span_ticks(segment) do
    first = ceil_to(segment.from, @tick_every)
    aligned = first |> Stream.iterate(&(&1 + @tick_every)) |> Enum.take_while(&(&1 <= segment.to))
    ats = if hd_gap(aligned, segment) > @tick_spacing, do: [segment.from | aligned], else: aligned

    Enum.map(ats, fn at -> %{at: at, x: segment.x + (at - segment.from) * @px_per_ms} end)
  end

  defp hd_gap([first | _], segment), do: (first - segment.from) * @px_per_ms
  defp hd_gap([], segment), do: segment.w

  defp ceil_to(t, step), do: div(t + step - 1, step) * step

  def ms(%DateTime{} = dt), do: DateTime.to_unix(dt, :millisecond)
end
