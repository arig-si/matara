defmodule MataraWeb.Components.Molecules.Gantt.Axis do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Molecules.Gantt.Now

  attr :ticks, :list, required: true
  attr :day, :string, required: true
  attr :now_x, :any, default: nil

  def axis(assigns) do
    ~H"""
    <div class="gantt-axis">
      <div class="gantt-label-cell gantt-axis-corner">{@day} · UTC</div>
      <div class="gantt-track">
        <span :for={tick <- @ticks} class="gantt-tick" style={"left:#{Float.round(tick.x, 1)}px"}>
          {label(tick)}
        </span>
        <Now.label :if={@now_x} x={@now_x} />
      </div>
    </div>
    """
  end

  defp label(%{at: at, new_day?: new_day?}) do
    dt = DateTime.from_unix!(at, :millisecond)
    time = Calendar.strftime(dt, "%H:%M")
    if new_day?, do: Calendar.strftime(dt, "%b %-d") <> " " <> time, else: time
  end
end
