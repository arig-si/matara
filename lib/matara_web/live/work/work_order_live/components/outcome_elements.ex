defmodule MataraWeb.Work.WorkOrderLive.Components.OutcomeElements do
  @moduledoc false
  use Phoenix.Component

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def quote(assigns) do
    ~H"""
    <blockquote class={["wop-outcome-quote", @class]} {@rest}>{render_slot(@inner_block)}</blockquote>
    """
  end

  attr :links, :list, required: true, doc: "maps with :label and :href"
  attr :class, :any, default: nil
  attr :rest, :global

  def link_list(assigns) do
    ~H"""
    <ul class={["wop-outcome-links", @class]} {@rest}>
      <li :for={link <- @links}>
        <a href={link.href} class="theme-link">{link.label}</a>
      </li>
    </ul>
    """
  end

  attr :class, :any, default: nil
  attr :rest, :global
  slot :inner_block, required: true

  def note(assigns) do
    ~H"""
    <p class={["wop-outcome-note", @class]} {@rest}>{render_slot(@inner_block)}</p>
    """
  end

  attr :class, :any, default: nil
  attr :tone, :atom, values: [:waiting, :accepted, :rejected], required: true
  slot :inner_block, required: true

  def badge(assigns) do
    ~H"""
    <span class={["wop-outcome-badge", @class]} data-tone={@tone}>{render_slot(@inner_block)}</span>
    """
  end

  attr :class, :any, default: nil
  slot :inner_block, required: true

  def meta(assigns) do
    ~H"""
    <p class={["wop-outcome-meta", @class]}>{render_slot(@inner_block)}</p>
    """
  end

  attr :id, :string, required: true
  attr :class, :any, default: nil
  slot :inner_block, required: true

  def entry(assigns) do
    ~H"""
    <section id={@id} class={["wop-outcome-entry", @class]}>{render_slot(@inner_block)}</section>
    """
  end
end
