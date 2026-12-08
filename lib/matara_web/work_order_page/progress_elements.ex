defmodule MataraWeb.WorkOrderPage.ProgressElements do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.Icon, only: [icon: 1]

  attr :label, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def strip(assigns) do
    ~H"""
    <ol class={["wop-progress", @class]} aria-label={@label} {@rest}>
      {render_slot(@inner_block)}
    </ol>
    """
  end

  attr :status, :atom, values: [:done, :current, :todo, :stopped, :cancelled], required: true
  attr :edge_status, :atom, values: [:done, :todo, nil], default: nil
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def step(assigns) do
    ~H"""
    <li
      class={["wop-progress-step", @class]}
      data-step-status={@status}
      data-edge-status={@edge_status}
      aria-current={@status == :current && "step"}
    >
      {render_slot(@inner_block)}
    </li>
    """
  end

  attr :status, :atom, required: true

  def bead(assigns) do
    ~H"""
    <span class="wop-progress-bead" aria-hidden="true">
      <.icon :if={@status == :done} name="hero-check-mini" class="size-3.5" />
      <.icon :if={@status == :cancelled} name="hero-x-mark-mini" class="size-3.5" />
    </span>
    """
  end

  attr :status_text, :string, required: true
  slot :inner_block, required: true

  def name(assigns) do
    ~H"""
    <span class="wop-progress-name">
      {render_slot(@inner_block)}<span class="sr-only"> ({@status_text})</span>
    </span>
    """
  end

  slot :inner_block, required: true

  def fact(assigns) do
    ~H"""
    <span class="wop-progress-fact">{render_slot(@inner_block)}</span>
    """
  end

  slot :inner_block, required: true

  def fact_part(assigns) do
    ~H"""
    <span class="wop-progress-fact-part">{render_slot(@inner_block)}</span>
    """
  end

  attr :at, DateTime, required: true

  def when_(assigns) do
    ~H"""
    <time
      datetime={DateTime.to_iso8601(@at)}
      title={Calendar.strftime(@at, "%b %-d, %Y at %H:%M UTC")}
    >
      {Calendar.strftime(@at, "%b %-d, %H:%M")} UTC
    </time>
    """
  end

  slot :inner_block, required: true

  def waiting(assigns) do
    ~H"""
    <span class="wop-progress-waiting">{render_slot(@inner_block)}</span>
    """
  end

  slot :inner_block, required: true

  def mark(assigns) do
    ~H"""
    <span class="wop-progress-mark">{render_slot(@inner_block)}</span>
    """
  end

  slot :inner_block, required: true

  def edge(assigns) do
    ~H"""
    <span class="wop-progress-edge">{render_slot(@inner_block)}</span>
    """
  end
end
