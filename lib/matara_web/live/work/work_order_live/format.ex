defmodule MataraWeb.Work.WorkOrderLive.Format do
  @moduledoc false

  def ago(seconds) when seconds < 60, do: "just now"
  def ago(seconds), do: duration(seconds) <> " ago"

  def stamp(at), do: Calendar.strftime(at, "%b %-d, %H:%M UTC")

  def duration(seconds) when seconds < 60, do: "under a minute"

  def duration(seconds) do
    minutes = div(seconds, 60)

    case {div(minutes, 1440), div(rem(minutes, 1440), 60), rem(minutes, 60)} do
      {0, 0, m} -> "#{m} min"
      {0, h, 0} -> "#{h} h"
      {0, h, m} -> "#{h} h #{m} min"
      {d, 0, _} -> "#{d} d"
      {d, h, _} -> "#{d} d #{h} h"
    end
  end
end
