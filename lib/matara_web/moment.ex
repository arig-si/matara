defmodule MataraWeb.Moment do
  @moduledoc """
  How the UI words a point in time: a short label relative to now, and the exact time.
  """

  def exact(at), do: Calendar.strftime(at, "%Y-%m-%d %H:%M:%S UTC")

  def relative(at, now) do
    seconds = DateTime.diff(now, at)
    days = Date.diff(DateTime.to_date(now), DateTime.to_date(at))

    cond do
      seconds < 60 -> "Just now"
      days == 1 -> "Yesterday"
      days != 0 -> Calendar.strftime(at, "%b %-d, %Y")
      seconds < 3600 -> "#{div(seconds, 60)} min ago"
      true -> "#{div(seconds, 3600)} h ago"
    end
  end

  def props(nil, _now), do: nil

  def props(at, now),
    do: %{datetime: DateTime.to_iso8601(at), label: relative(at, now), exact: exact(at)}
end
