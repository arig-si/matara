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
  slot :inner_block, required: true

  def fact(assigns) do
    ~H"""
    <span class="wop-summary-fact">
      <span class="wop-summary-fact-label">{@label}</span>
      <strong>{render_slot(@inner_block)}</strong>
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

  attr :at, DateTime, required: true

  def moment(assigns) do
    ~H"""
    <time datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%b %-d, %Y at %H:%M UTC")}</time>
    """
  end
end
