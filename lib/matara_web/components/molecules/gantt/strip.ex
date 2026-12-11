defmodule MataraWeb.Components.Molecules.Gantt.Strip do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Molecules.Gantt.Bar
  alias MataraWeb.Components.Molecules.Gantt.Now
  alias MataraWeb.Components.Molecules.Gantt.WindowBox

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
        <Bar.bar
          :if={item.bars.shown?}
          kind={:span}
          left={item.bars.span.left}
          width={item.bars.span.width}
        />
        <Bar.bar :for={w <- item.bars.work} kind={:work} left={w.left} width={w.width} />
        <Bar.bar
          :for={n <- item.bars.needs}
          kind={:needs}
          left={n.left}
          width={n.width}
        />
        <Bar.bar :for={h <- item.bars.blocked} kind={:blocked} left={h.left} width={h.width} />
      </div>
      <Now.strip_line :if={@now_x} x={@now_x} />
      <WindowBox.window_box />
    </div>
    """
  end
end
