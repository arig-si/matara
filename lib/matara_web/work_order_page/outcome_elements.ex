defmodule MataraWeb.WorkOrderPage.OutcomeElements do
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
end
