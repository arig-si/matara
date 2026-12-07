defmodule MataraWeb.WorkOrderPage.OutcomeElements do
  @moduledoc false
  use Phoenix.Component

  alias MataraWeb.WorkOrderPage.Markdown
  alias Phoenix.LiveView.JS

  @long_text 600

  attr :id, :string, required: true
  attr :text, :string, required: true
  attr :more, :string, required: true
  attr :less, :string, required: true

  def expandable_markdown(assigns) do
    assigns = assign(assigns, :long?, long?(assigns.text))

    ~H"""
    <div class="wop-expandable" data-long={@long?}>
      <Markdown.markdown id={@id} text={@text} />
      <.toggle :if={@long?} controls={@id} more={@more} less={@less} />
    </div>
    """
  end

  attr :controls, :string, required: true
  attr :more, :string, required: true
  attr :less, :string, required: true

  def toggle(assigns) do
    ~H"""
    <button
      type="button"
      class="wop-outcome-toggle theme-link"
      aria-expanded="false"
      aria-controls={@controls}
      phx-click={JS.toggle_attribute({"aria-expanded", "true", "false"})}
    >
      <span class="wop-outcome-toggle-more">{@more}</span>
      <span class="wop-outcome-toggle-less">{@less}</span>
    </button>
    """
  end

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

  defp long?(text),
    do: String.length(text) > @long_text or length(String.split(text, "\n")) > 14
end
