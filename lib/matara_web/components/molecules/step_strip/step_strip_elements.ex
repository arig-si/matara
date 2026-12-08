defmodule MataraWeb.Components.Molecules.StepStrip.StepStripElements do
  @moduledoc false
  use Phoenix.Component

  import MataraWeb.Components.Icon, only: [icon: 1]

  attr :label, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def strip(assigns) do
    ~H"""
    <ol class={["step-strip", @class]} aria-label={@label} {@rest}>
      {render_slot(@inner_block)}
    </ol>
    """
  end

  attr :status, :atom, values: [:done, :current, :todo, :stopped], required: true
  slot :inner_block, required: true

  def step(assigns) do
    ~H"""
    <li
      class="step-strip-step"
      data-step-status={@status}
      aria-current={@status == :current && "step"}
    >
      {render_slot(@inner_block)}
    </li>
    """
  end

  attr :status, :atom, required: true

  def bead(assigns) do
    ~H"""
    <span class="step-strip-bead" aria-hidden="true">
      <.icon :if={@status == :done} name="hero-check-mini" class="size-3.5" />
      <.icon :if={@status == :stopped} name="hero-x-mark-mini" class="size-3.5" />
    </span>
    """
  end

  attr :status_text, :string, required: true
  slot :inner_block, required: true

  def label(assigns) do
    ~H"""
    <span class="step-strip-label">
      {render_slot(@inner_block)}<span class="sr-only"> ({@status_text})</span>
    </span>
    """
  end

  slot :inner_block, required: true

  def text(assigns) do
    ~H"""
    <span class="step-strip-text">{render_slot(@inner_block)}</span>
    """
  end

  attr :href, :string, default: nil
  slot :inner_block, required: true

  def mark(%{href: nil} = assigns) do
    ~H"""
    <span class="step-strip-mark">{render_slot(@inner_block)}</span>
    """
  end

  def mark(assigns) do
    ~H"""
    <a class="step-strip-mark" href={@href}>{render_slot(@inner_block)}</a>
    """
  end

  slot :inner_block, required: true

  def edge(assigns) do
    ~H"""
    <span class="step-strip-edge">{render_slot(@inner_block)}</span>
    """
  end

  attr :class, :any, default: nil
  slot :inner_block, required: true

  def wrap(assigns) do
    ~H"""
    <div class={["step-strip-wrap", @class]}>{render_slot(@inner_block)}</div>
    """
  end

  slot :inner_block, required: true

  def notes(assigns) do
    ~H"""
    <ul class="step-strip-notes">{render_slot(@inner_block)}</ul>
    """
  end

  attr :current?, :boolean, default: false
  slot :inner_block, required: true

  def note(assigns) do
    ~H"""
    <li class="step-strip-note" data-current={@current?}>{render_slot(@inner_block)}</li>
    """
  end
end
