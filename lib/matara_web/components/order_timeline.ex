defmodule MataraWeb.Components.OrderTimeline do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.Components.Svg
  alias MataraWeb.OrderTimeline.Layout

  @legend [
    {:swatch, "working", "agent working"},
    {:swatch, "in_work", "in work"},
    {:swatch, "in_handoff", "waiting to start"},
    {:swatch, "in_review", "returned, in review"},
    {:swatch, "paused", "paused"},
    {:ask_to_customer, nil, "Ask to the customer"},
    {:ask_between_stations, nil, "Ask between Stations"},
    {:send_back, nil, "sent back"}
  ]

  attr :timeline, :map, required: true
  attr :label, :string, required: true

  def order_timeline(assigns) do
    layout = Layout.build(assigns.timeline)
    assigns = assign(assigns, layout: layout, legend: legend_items(@legend))

    ~H"""
    <Svg.canvas width={@layout.width} height={@layout.height} label={@label} class="order-timeline">
      <.legend items={@legend} />
      <.time_axis ticks={@layout.ticks} top={@layout.body_top} height={@layout.body_height} />
      <.collapsed_band
        :for={gap <- @layout.gaps}
        gap={gap}
        top={@layout.body_top}
        height={@layout.body_height}
      />
      <.item_row :for={row <- @layout.rows} row={row} layout={@layout} />
    </Svg.canvas>
    """
  end

  attr :items, :list, required: true

  defp legend(assigns) do
    ~H"""
    <Svg.group :for={item <- @items} transform={"translate(#{item.x} 12)"}>
      <.legend_key kind={item.kind} state={item.state} />
      <Svg.text x="20" y="4" class="tl-text tl-muted">{item.label}</Svg.text>
    </Svg.group>
    """
  end

  attr :kind, :atom, required: true
  attr :state, :string, default: nil

  defp legend_key(%{kind: :swatch, state: "working"} = assigns) do
    ~H"""
    <Svg.rect x="0" y="-6" width="14" height="12" radius="2" class="tl-working" />
    """
  end

  defp legend_key(%{kind: :swatch} = assigns) do
    ~H"""
    <Svg.rect
      x="0"
      y="-3"
      width="14"
      height="6"
      radius="2"
      class={["tl-state", "tl-state-#{@state}"]}
      data-work-state={@state}
    />
    """
  end

  defp legend_key(assigns) do
    ~H"""
    <.mark_shape kind={@kind} x={7} cy={0} />
    """
  end

  attr :ticks, :list, required: true
  attr :top, :integer, required: true
  attr :height, :integer, required: true

  defp time_axis(assigns) do
    ~H"""
    <Svg.group :for={tick <- @ticks}>
      <Svg.line x1={r(tick.x)} y1={@top - 8} x2={r(tick.x)} y2={@top + @height} class="tl-grid" />
      <Svg.text x={r(tick.x)} y={@top - 14} anchor="middle" class="tl-tick tl-muted">
        {tick.label}
      </Svg.text>
    </Svg.group>
    """
  end

  attr :gap, :map, required: true
  attr :top, :integer, required: true
  attr :height, :integer, required: true

  defp collapsed_band(assigns) do
    ~H"""
    <Svg.group>
      <Svg.rect
        x={r(@gap.x)}
        y={@top - 8}
        width={@gap.width}
        height={@height + 8}
        class="tl-gap"
      >
        <Svg.tooltip>{@gap.length} collapsed: {@gap.reason}</Svg.tooltip>
      </Svg.rect>
      <Svg.text
        x={r(@gap.x + @gap.width / 2)}
        y={@top + 44}
        anchor="middle"
        class="tl-tick tl-muted tl-gap-length"
      >
        {@gap.length}
      </Svg.text>
      <Svg.text
        x="0"
        y="0"
        transform={"translate(#{r(@gap.x + @gap.width / 2 + 4)} #{@top + 60}) rotate(90)"}
        class="tl-tick tl-muted"
      >
        {@gap.reason}
      </Svg.text>
    </Svg.group>
    """
  end

  attr :row, :map, required: true
  attr :layout, :map, required: true

  defp item_row(assigns) do
    ~H"""
    <Svg.group>
      <Svg.line
        x1="0"
        y1={@row.bottom}
        x2={@layout.width}
        y2={@row.bottom}
        class="tl-row-line"
      />
      <Svg.text x={@row.indent} y={r(@row.cy + 4)} class={["tl-text", @row.root? && "tl-root"]}>
        <Svg.tooltip>{@row.full_title}</Svg.tooltip>
        {@row.title}
      </Svg.text>
      <Svg.text x={@layout.label_width - 12} y={r(@row.cy + 4)} anchor="end" class="tl-text tl-muted">
        {@row.station}
      </Svg.text>
      <Svg.rect
        :for={state <- @row.states}
        x={r(state.x)}
        y={r(@row.cy - 3)}
        width={r(state.width)}
        height="6"
        radius="2"
        class={["tl-state", "tl-state-#{state.state}"]}
        data-work-state={state.state}
      >
        <Svg.tooltip>{String.replace(state.state, "_", " ")} · {state.length}</Svg.tooltip>
      </Svg.rect>
      <Svg.rect
        :for={work <- @row.working}
        x={r(work.x)}
        y={r(@row.cy - 7)}
        width={r(work.width)}
        height="14"
        radius="2"
        class="tl-working"
      >
        <Svg.tooltip>agent working · {work.length}</Svg.tooltip>
      </Svg.rect>
      <Svg.circle
        :if={@row.ended}
        cx={r(@row.ended.x)}
        cy={r(@row.cy)}
        radius="3"
        class={"tl-ended tl-ended-#{@row.ended.kind}"}
      />
      <.mark :for={mark <- @row.marks} mark={mark} cy={@row.cy} />
      <Svg.text x={@layout.spend_x} y={r(@row.cy + 4)} anchor="end" class="tl-text">
        {MataraWeb.WorkComponents.usd(@row.spend_nano)}
      </Svg.text>
    </Svg.group>
    """
  end

  attr :mark, :map, required: true
  attr :cy, :any, required: true

  defp mark(assigns) do
    ~H"""
    <.mark_shape kind={@mark.kind} x={r(@mark.x)} cy={r(@cy)}>
      <Svg.tooltip>{mark_label(@mark.kind)} · {@mark.by}: {@mark.text}</Svg.tooltip>
    </.mark_shape>
    """
  end

  attr :kind, :atom, required: true
  attr :x, :any, required: true
  attr :cy, :any, required: true
  slot :inner_block

  defp mark_shape(%{kind: :send_back} = assigns) do
    ~H"""
    <Svg.path d={back_path(@x, @cy)} class="tl-mark tl-send-back">
      {render_slot(@inner_block)}
    </Svg.path>
    """
  end

  defp mark_shape(assigns) do
    ~H"""
    <Svg.path d={diamond_path(@x, @cy)} class={["tl-mark", mark_class(@kind)]}>
      {render_slot(@inner_block)}
    </Svg.path>
    """
  end

  defp diamond_path(x, cy) do
    "M#{r(x)} #{r(cy - 9)} l6 9 l-6 9 l-6 -9z"
  end

  defp back_path(x, cy) do
    "M#{r(x)} #{r(cy + 10)} v-20 M#{r(x)} #{r(cy - 10)} l-5 4 M#{r(x)} #{r(cy - 10)} l5 4"
  end

  defp mark_class(:ask_to_customer), do: "tl-ask-customer"
  defp mark_class(:ask_between_stations), do: "tl-ask-stations"

  defp mark_label(:ask_to_customer), do: "Ask to the customer"
  defp mark_label(:ask_between_stations), do: "Ask between Stations"
  defp mark_label(:send_back), do: "sent back"

  defp legend_items(items) do
    items
    |> Enum.map_reduce(0, fn {kind, state, label}, x ->
      {%{kind: kind, state: state, label: label, x: x + 8}, x + 28 + String.length(label) * 6.4}
    end)
    |> elem(0)
  end

  defp r(n) when is_integer(n), do: n
  defp r(n), do: Float.round(n * 1.0, 1)
end
