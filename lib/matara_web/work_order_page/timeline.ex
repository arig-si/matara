defmodule MataraWeb.WorkOrderPage.Timeline do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Card

  alias MataraWeb.WorkOrderPage.{
    TimelineAxis,
    TimelineBand,
    TimelineRow,
    TimelineScale
  }

  attr :data, :any, required: true

  def timeline(assigns) do
    scale = TimelineScale.build(assigns.data)

    assigns =
      assign(assigns,
        scale: scale,
        bands: Enum.filter(scale.segments, &(&1.kind == :band)),
        rows:
          Enum.map(assigns.data.work_items, &Map.put(&1, :bars, TimelineScale.bars(scale, &1))),
        day: Calendar.strftime(assigns.data.started_at, "%b %-d")
      )

    ~H"""
    <Card.card variant="theme-panel" class="wop-timeline" aria-labelledby="work-order-timeline-label">
      <h2 id="work-order-timeline-label" class="theme-heading">Timeline</h2>
      <div class="tl-scroll">
        <div id="work-order-timeline" class="tl-body" style={"--tl-width:#{ceil(@scale.width)}px"}>
          <TimelineAxis.axis ticks={@scale.ticks} day={@day} />
          <TimelineRow.row
            :for={item <- @rows}
            href={"/dev/work-orders/#{@data.order_id}?item=#{item.id}"}
            selected={item.id == @data.selected_id}
            title={if item.root?, do: item.station || item.title, else: item.title}
            station={unless item.root?, do: item.station}
            span={item.bars.span}
            work={item.bars.work}
          />
          <TimelineBand.band
            :for={band <- @bands}
            left={band.x}
            width={band.w}
            duration={TimelineScale.duration(band.from, band.to)}
            reason={band.reason}
          />
        </div>
      </div>
    </Card.card>
    """
  end
end
