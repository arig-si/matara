defmodule MataraWeb.WorkOrderPage.GanttStrip do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.{GanttBar, GanttNow, GanttWindowBox}

  attr :rows, :list, required: true
  attr :bands, :list, required: true
  attr :now_x, :any, default: nil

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
        <GanttBar.bar
          :if={item.bars.shown?}
          kind={:span}
          left={item.bars.span.left}
          width={item.bars.span.width}
        />
        <GanttBar.bar :for={w <- item.bars.work} kind={:work} left={w.left} width={w.width} />
        <GanttBar.bar
          :for={n <- item.bars.needs}
          kind={:needs}
          left={n.left}
          width={n.width}
        />
        <GanttBar.bar :for={h <- item.bars.held} kind={:held} left={h.left} width={h.width} />
      </div>
      <GanttNow.strip_line :if={@now_x} x={@now_x} />
      <GanttWindowBox.window_box />
    </div>
    """
  end
end
