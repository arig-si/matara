defmodule MataraWeb.WorkOrderPage.GanttRow do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.GanttBar

  attr :href, :string, required: true
  attr :selected, :boolean, default: false
  attr :title, :string, required: true
  attr :station, :string, default: nil
  attr :bars, :map, required: true

  def row(assigns) do
    ~H"""
    <.link patch={@href} class="gantt-row" aria-current={@selected && "true"}>
      <span class="gantt-label-cell">
        <span class="gantt-title">{@title}</span>
        <span :if={@station} class="gantt-station">{@station}</span>
      </span>
      <span class="gantt-track">
        <GanttBar.bar :if={@bars.shown?} kind={:span} left={@bars.span.left} width={@bars.span.width} />
        <GanttBar.bar :for={w <- @bars.work} kind={:work} left={w.left} width={w.width} />
        <GanttBar.bar :for={n <- @bars.needs} kind={:needs} left={n.left} width={n.width} />
      </span>
    </.link>
    """
  end
end
