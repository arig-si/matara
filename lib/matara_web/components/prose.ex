defmodule MataraWeb.Components.Prose do
  @moduledoc false
  use Phoenix.Component

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def stack(assigns) do
    ~H"""
    <div class={["prose-stack", @class]} {@rest}>{render_slot(@inner_block)}</div>
    """
  end

  attr :level, :integer, values: [1, 2], default: 1
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def heading(%{level: 1} = assigns) do
    ~H"""
    <h1 class={["theme-title", @class]} {@rest}>{render_slot(@inner_block)}</h1>
    """
  end

  def heading(assigns) do
    ~H"""
    <h2 class={["theme-heading", @class]} {@rest}>{render_slot(@inner_block)}</h2>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def paragraph(assigns) do
    ~H"""
    <p class={["order-meta", @class]} {@rest}>{render_slot(@inner_block)}</p>
    """
  end
end
