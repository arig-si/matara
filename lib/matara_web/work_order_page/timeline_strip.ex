defmodule MataraWeb.WorkOrderPage.TimelineStrip do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.{TimelineBar, TimelineWindowBox}

  attr :rows, :list, required: true
  attr :bands, :list, required: true

  def strip(assigns) do
    assigns = assign(assigns, pitch: max(2, min(4, div(80, max(length(assigns.rows), 1)))))

    ~H"""
    <div class="tl-strip" data-tl-strip style={"--tl-pitch:#{@pitch}px"}>
      <div
        :for={band <- @bands}
        class="tl-strip-band"
        style={"--l:#{Float.round(band.x, 1)};--w:#{band.w}"}
      >
      </div>
      <div :for={item <- @rows} class="tl-strip-row">
        <TimelineBar.bar kind={:span} left={item.bars.span.left} width={item.bars.span.width} />
        <TimelineBar.bar :for={w <- item.bars.work} kind={:work} left={w.left} width={w.width} />
      </div>
      <TimelineWindowBox.window_box />
    </div>
    """
  end
end
