defmodule MataraWeb.WorkOrderPage.TimelineScale do
  @moduledoc false

  @px_per_ms 20 / 60_000
  @band_width 72
  @min_gap :timer.minutes(10)
  @tick_every :timer.minutes(5)
  @tick_spacing 60

  def build(%{started_at: started_at, work_items: work_items}) do
    t0 = ms(started_at)
    t1 = last_time(work_items, t0)
    root_states = work_items |> List.first(%{}) |> Map.get(:states, [])

    active = work_items |> Enum.flat_map(&active(&1, t1)) |> merge()

    gaps =
      active
      |> boundaries(t0, t1)
      |> Enum.filter(fn {from, to} -> to - from >= @min_gap end)
      |> Enum.map(fn {from, to} -> {from, to, reason(root_states, div(from + to, 2))} end)

    segments = segments(gaps, t0, t1)

    %{
      segments: segments,
      width: segments |> List.last() |> then(&(&1.x + &1.w)),
      ticks: ticks(segments),
      t1: t1
    }
  end

  def bars(scale, item) do
    from = ms(item.started_at)
    to = if item.ended_at, do: ms(item.ended_at), else: scale.t1
    work = active(item, scale.t1)

    %{
      span: range(scale, from, to),
      work: Enum.map(work, fn {f, t} -> range(scale, f, t) end)
    }
  end

  def duration(from, to) do
    minutes = div(to - from, 60_000)

    case {div(minutes, 60), rem(minutes, 60)} do
      {0, m} -> "#{m}m"
      {h, 0} -> "#{h}h"
      {h, m} -> "#{h}h #{m}m"
    end
  end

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
      %{state: "paused"} -> "Paused, out of budget"
      %{state: "in_review"} -> "Delivered, waiting for customer"
      _ -> "Nothing running"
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

  defp ticks(segments) do
    segments
    |> Enum.filter(&(&1.kind == :span))
    |> Enum.flat_map(&span_ticks/1)
    |> Enum.map_reduce(nil, fn tick, previous ->
      day = tick.at |> DateTime.from_unix!(:millisecond) |> DateTime.to_date()
      {Map.put(tick, :new_day?, previous != nil and day != previous), day}
    end)
    |> elem(0)
  end

  defp span_ticks(segment) do
    first = ceil_to(segment.from, @tick_every)
    aligned = Stream.iterate(first, &(&1 + @tick_every)) |> Enum.take_while(&(&1 <= segment.to))
    ats = if hd_gap(aligned, segment) > @tick_spacing, do: [segment.from | aligned], else: aligned

    Enum.map(ats, fn at -> %{at: at, x: segment.x + (at - segment.from) * @px_per_ms} end)
  end

  defp hd_gap([first | _], segment), do: (first - segment.from) * @px_per_ms
  defp hd_gap([], segment), do: segment.w

  defp ceil_to(t, step), do: div(t + step - 1, step) * step

  def ms(%DateTime{} = dt), do: DateTime.to_unix(dt, :millisecond)
end
