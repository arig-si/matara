defmodule MataraWeb.Components.Svg do
  @moduledoc false
  use Phoenix.Component

  attr :width, :any, required: true
  attr :height, :any, required: true
  attr :label, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def canvas(assigns) do
    ~H"""
    <svg
      viewBox={"0 0 #{@width} #{@height}"}
      width="100%"
      role="img"
      aria-label={@label}
      class={@class}
      {@rest}
    >
      {render_slot(@inner_block)}
    </svg>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(transform)
  slot :inner_block, required: true

  def group(assigns) do
    ~H"""
    <g class={@class} {@rest}>{render_slot(@inner_block)}</g>
    """
  end

  attr :x, :any, required: true
  attr :y, :any, required: true
  attr :width, :any, required: true
  attr :height, :any, required: true
  attr :radius, :any, default: nil
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block

  def rect(assigns) do
    ~H"""
    <rect x={@x} y={@y} width={@width} height={@height} rx={@radius} class={@class} {@rest}>
      {render_slot(@inner_block)}
    </rect>
    """
  end

  attr :x1, :any, required: true
  attr :y1, :any, required: true
  attr :x2, :any, required: true
  attr :y2, :any, required: true
  attr :class, :any, default: nil
  attr :rest, :global

  def line(assigns) do
    ~H"""
    <line x1={@x1} y1={@y1} x2={@x2} y2={@y2} class={@class} {@rest} />
    """
  end

  attr :cx, :any, required: true
  attr :cy, :any, required: true
  attr :radius, :any, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block

  def circle(assigns) do
    ~H"""
    <circle cx={@cx} cy={@cy} r={@radius} class={@class} {@rest}>{render_slot(@inner_block)}</circle>
    """
  end

  attr :d, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block

  def path(assigns) do
    ~H"""
    <path d={@d} class={@class} {@rest}>{render_slot(@inner_block)}</path>
    """
  end

  attr :x, :any, required: true
  attr :y, :any, required: true
  attr :anchor, :string, values: ["start", "middle", "end"], default: "start"
  attr :class, :any, default: nil
  attr :rest, :global, include: ~w(transform)
  slot :inner_block, required: true

  def text(assigns) do
    ~H"""
    <text x={@x} y={@y} text-anchor={@anchor} class={@class} {@rest}>
      {render_slot(@inner_block)}
    </text>
    """
  end

  slot :inner_block, required: true

  def tooltip(assigns) do
    ~H"""
    <title>{render_slot(@inner_block)}</title>
    """
  end
end
