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

  attr :state, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def status(assigns) do
    ~H"""
    <span class={["work-status", @class]} data-work-state={@state}>
      <MataraWeb.WorkComponents.state_bead state={@state} />
      {render_slot(@inner_block)}
    </span>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def state_line(assigns) do
    ~H"""
    <p class={["wop-summary-state-line", @class]} {@rest}>{render_slot(@inner_block)}</p>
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

  attr :at, DateTime, required: true
  attr :seconds, :integer, required: true

  def ago(assigns) do
    ~H"""
    <time
      datetime={DateTime.to_iso8601(@at)}
      title={Calendar.strftime(@at, "%b %-d, %Y at %H:%M UTC")}
    >
      {MataraWeb.WorkOrderPage.Format.ago(@seconds)}
    </time>
    """
  end

  attr :at, DateTime, required: true

  def moment(assigns) do
    ~H"""
    <time datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(@at, "%b %-d, %Y at %H:%M UTC")}</time>
    """
  end
end
