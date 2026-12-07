defmodule MataraWeb.OrderTimeline.Layout do
  @moduledoc false

  @label_width 320
  @track_width 740
  @spend_width 76
  @gap_width 56
  @min_gap 480
  @head_height 52
  @row_height 26
  @title_length 34
  @working_states ~w(in_handoff in_work)

  def build(%{started_at: started_at, duration: duration, rows: rows}) do
    rows = Enum.map(rows, &clip_working/1)
    root = List.first(rows)
    gaps = find_gaps(rows, duration, root)
    active = duration - Enum.sum(for g <- gaps, do: g.to - g.from)
    scale = (@track_width - @gap_width * length(gaps)) / active
    at = &place(&1, gaps, 0.0, 0.0, scale)
    body = @head_height + @row_height * length(rows)

    %{
      width: @label_width + @track_width + @spend_width,
      height: body + 8,
      body_top: @head_height,
      body_height: @row_height * length(rows),
      label_width: @label_width,
      spend_x: @label_width + @track_width + @spend_width - 4,
      ticks: ticks(started_at, duration, gaps, active, at),
      gaps: Enum.map(gaps, &gap_band(&1, at)),
      rows: rows |> Enum.with_index() |> Enum.map(fn {row, n} -> row_layout(row, n, at) end)
    }
  end

  def duration_label(seconds) do
    seconds = round(seconds)
    hours = div(seconds, 3600)
    minutes = div(rem(seconds, 3600), 60)

    cond do
      hours > 0 -> "#{hours}h#{String.pad_leading(Integer.to_string(minutes), 2, "0")}"
      minutes > 0 -> "#{minutes}m"
      true -> "#{seconds}s"
    end
  end

  defp clip_working(row) do
    working =
      for %{from: from, to: to} <- row.working,
          %{state: state, from: s_from, to: s_to} <- row.states,
          state in @working_states,
          min(to, s_to) > max(from, s_from),
          do: {max(from, s_from), min(to, s_to)}

    Map.put(row, :working, working)
  end

  defp find_gaps(rows, duration, root) do
    busy = Enum.flat_map(rows, & &1.working)

    points =
      [0, duration]
      |> Enum.concat(for r <- rows, s <- r.states, t <- [s.from, s.to], do: t)
      |> Enum.concat(for r <- rows, m <- r.marks, do: m.at)
      |> Enum.concat(for {a, b} <- busy, t <- [a, b], do: t)
      |> Enum.uniq()
      |> Enum.sort()

    points
    |> Enum.zip(Enum.drop(points, 1))
    |> Enum.filter(fn {a, b} ->
      b - a > @min_gap and not Enum.any?(busy, fn {x, y} -> x < a + 1 and y > b - 1 end)
    end)
    |> Enum.map(fn {a, b} -> %{from: a, to: b, reason: reason(root, a, b)} end)
  end

  defp reason(root, from, to) do
    case Enum.find(root.states, &(&1.from <= from + 1 and &1.to >= to - 1)) do
      %{state: "paused"} -> "paused, out of budget"
      %{state: "in_review"} -> "delivered, waiting for the customer"
      _ -> "nothing happening"
    end
  end

  defp place(t, [], x, prev, scale), do: x + (t - prev) * scale

  defp place(t, [%{from: a, to: b} | rest], x, prev, scale) do
    cond do
      t <= a -> x + (t - prev) * scale
      t < b -> x + (a - prev) * scale + @gap_width * (t - a) / (b - a)
      true -> place(t, rest, x + (a - prev) * scale + @gap_width, b, scale)
    end
  end

  defp ticks(started_at, duration, gaps, active, at) do
    step = if active < 5400, do: 300, else: 600

    0..trunc(duration)//step
    |> Enum.reject(fn t -> Enum.any?(gaps, &(&1.from < t and t < &1.to)) end)
    |> Enum.map(fn t ->
      %{
        x: @label_width + at.(t),
        label: started_at |> NaiveDateTime.add(t) |> Calendar.strftime("%H:%M")
      }
    end)
  end

  defp gap_band(gap, at) do
    %{
      x: @label_width + at.(gap.from),
      width: @gap_width,
      length: duration_label(gap.to - gap.from),
      reason: gap.reason
    }
  end

  defp row_layout(row, n, at) do
    top = @head_height + n * @row_height
    cy = top + @row_height / 2
    x = &(@label_width + at.(&1))
    span = fn from, to -> {x.(from), max(x.(to) - x.(from), 1.5)} end

    %{
      id: row.id,
      root?: row.root?,
      title: truncate(row.title),
      full_title: row.title,
      station: row.station,
      spend_nano: row.spent_nano,
      top: top,
      cy: cy,
      bottom: top + @row_height,
      indent: if(row.root?, do: 0, else: 14),
      states:
        for s <- row.states do
          {sx, sw} = span.(s.from, s.to)
          %{state: s.state, x: sx, width: sw, length: duration_label(s.to - s.from)}
        end,
      working:
        for {a, b} <- row.working do
          {wx, ww} = span.(a, b)
          %{x: wx, width: ww, length: duration_label(b - a)}
        end,
      marks: for(m <- row.marks, do: %{kind: m.kind, x: x.(m.at), by: m.by, text: m.text}),
      ended: row.ended && %{kind: row.ended, x: x.(List.last(row.states).to) + 5}
    }
  end

  defp truncate(title) do
    if String.length(title) > @title_length,
      do: String.slice(title, 0, @title_length) <> "…",
      else: title
  end
end
