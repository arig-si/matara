defmodule MataraWeb.WorkOrderPage.SummaryElements do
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

  def facts(assigns) do
    ~H"""
    <p class={["wop-summary-facts", @class]} {@rest}>{render_slot(@inner_block)}</p>
    """
  end

  attr :label, :string, required: true
  attr :flag, :string, default: nil
  slot :inner_block, required: true

  def fact(assigns) do
    ~H"""
    <span class="wop-summary-fact" data-flagged={!!@flag}>
      <span class="wop-summary-fact-label">{@label}</span>
      <strong>{render_slot(@inner_block)}</strong>
      <span :if={@flag} class="wop-summary-fact-flag">{@flag}</span>
    </span>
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
