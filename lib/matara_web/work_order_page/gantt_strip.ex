defmodule MataraWeb.WorkOrderPage.GanttStrip do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.{GanttBar, GanttWindowBox}

  attr :rows, :list, required: true
  attr :bands, :list, required: true

  def strip(assigns) do
    assigns = assign(assigns, pitch: max(2, min(4, div(80, max(length(assigns.rows), 1)))))

    ~H"""
    <div class="gantt-strip" data-gantt-strip style={"--gantt-pitch:#{@pitch}px"}>
      <div
        :for={band <- @bands}
        class="gantt-strip-band"
        style={"--l:#{Float.round(band.x, 1)};--w:#{band.w}"}
      >
      </div>
      <div :for={item <- @rows} class="gantt-strip-row">
        <GanttBar.bar kind={:span} left={item.bars.span.left} width={item.bars.span.width} />
        <GanttBar.bar :for={w <- item.bars.work} kind={:work} left={w.left} width={w.width} />
      </div>
      <GanttWindowBox.window_box />
    </div>
    """
  end
end
