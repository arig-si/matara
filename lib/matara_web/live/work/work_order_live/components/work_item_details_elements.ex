defmodule MataraWeb.Work.WorkOrderLive.Components.WorkItemDetailsElements do
  @moduledoc false
  use Phoenix.Component

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def title(assigns) do
    ~H"""
    <h2 class={["theme-heading wop-details-title", @class]} {@rest}>{render_slot(@inner_block)}</h2>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def station(assigns) do
    ~H"""
    <span class={["wop-details-station", @class]} {@rest}>{render_slot(@inner_block)}</span>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def section(assigns) do
    ~H"""
    <section class={["wop-details-section", @class]} aria-labelledby={"#{@id}-label"}>
      <h3 id={"#{@id}-label"} class="theme-label">{@label}</h3>
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def happenings(assigns) do
    ~H"""
    <ol class={["wop-happenings", @class]} {@rest}>{render_slot(@inner_block)}</ol>
    """
  end

  attr :kind, :atom, required: true
  attr :at, DateTime, required: true
  attr :heading, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block

  def happening(assigns) do
    ~H"""
    <li class={["wop-happening", @class]} data-kind={@kind}>
      <p class="wop-happening-head">
        <strong>{@heading}</strong>
        <.clock at={@at} />
      </p>
      {render_slot(@inner_block)}
    </li>
    """
  end

  attr :at, DateTime, required: true

  def clock(assigns) do
    ~H"""
    <time class="wop-happening-time" datetime={DateTime.to_iso8601(@at)}>{Calendar.strftime(
      @at,
      "%b %-d, %H:%M UTC"
    )}</time>
    """
  end

  attr :href, :string, required: true

  def transcript_link(assigns) do
    ~H"""
    <a href={@href} class="wop-details-transcript theme-link">Transcript</a>
    """
  end

  attr :class, :any, default: nil
  slot :inner_block, required: true

  def hold(assigns) do
    ~H"""
    <section class={["wop-hold", @class]} aria-labelledby="wop-hold-label">
      {render_slot(@inner_block)}
    </section>
    """
  end

  attr :since, :any, default: nil

  def hold_heading(assigns) do
    ~H"""
    <h3 id="wop-hold-label" class="theme-label wop-hold-heading">
      On hold<span :if={@since}> since <.clock at={@since} /></span>
    </h3>
    """
  end
end
