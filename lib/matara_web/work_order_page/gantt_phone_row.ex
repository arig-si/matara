defmodule MataraWeb.WorkOrderPage.GanttPhoneRow do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.GanttBar

  attr :href, :string, required: true
  attr :selected, :boolean, default: false
  attr :title, :string, required: true
  attr :station, :string, default: nil
  attr :span, :map, required: true
  attr :work, :list, required: true

  def row(assigns) do
    ~H"""
    <.link
      patch={@href}
      class="gantt-phone-row"
      aria-current={@selected && "true"}
      data-from={Float.round(@span.left, 1)}
      data-to={Float.round(@span.left + @span.width, 1)}
    >
      <span class="gantt-phone-head-line">
        <span class="gantt-phone-title">{@title}</span>
        <span :if={@station} class="gantt-station">{@station}</span>
      </span>
      <span class="gantt-track">
        <GanttBar.bar kind={:span} left={@span.left} width={@span.width} />
        <GanttBar.bar :for={w <- @work} kind={:work} left={w.left} width={w.width} />
        <i class="gantt-arrow gantt-arrow-left"></i>
        <i class="gantt-arrow gantt-arrow-right"></i>
      </span>
    </.link>
    """
  end
end
