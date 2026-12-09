defmodule MataraWeb.Components.Molecules.Timestamp do
  @moduledoc false
  use Phoenix.Component

  attr :at, :any, required: true
  attr :now, :any, required: true

  def timestamp(assigns) do
    assigns = assign(assigns, :exact, Calendar.strftime(assigns.at, "%Y-%m-%d %H:%M:%S UTC"))

    ~H"""
    <time class="timestamp" tabindex="0" datetime={DateTime.to_iso8601(@at)} aria-label={@exact}>
      {relative_time(@at, @now)}<span aria-hidden="true">{@exact}</span>
    </time>
    """
  end

  defp relative_time(at, now) do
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
end
