defmodule MataraWeb.Work.WorkOrderLive.Components.SummaryElements do
  @moduledoc false
  use Phoenix.Component

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def title(assigns) do
    ~H"""
    <h1 class={["theme-title wop-summary-title", @class]} {@rest}>{render_slot(@inner_block)}</h1>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def details(assigns) do
    ~H"""
    <p class={["wop-summary-details", @class]} {@rest}>{render_slot(@inner_block)}</p>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def actions(assigns) do
    ~H"""
    <div class={["wop-summary-actions", @class]} {@rest}>{render_slot(@inner_block)}</div>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def action(assigns) do
    ~H"""
    <button type="button" class={["wop-summary-action", @class]} {@rest}>
      {render_slot(@inner_block)}
    </button>
    """
  end
end
