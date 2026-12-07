defmodule MataraWeb.WorkOrderPage.OutcomeElements do
  @moduledoc false
  use Phoenix.Component

  alias MDEx.Document
  alias Phoenix.LiveView.JS

  attr :text, :string, required: true
  attr :id, :string, required: true
  attr :class, :any, default: nil

  def markdown(assigns) do
    assigns = assign(assigns, :html, render(assigns.text))

    ~H"""
    <div id={@id} class={["wop-prose", @class]}>{@html}</div>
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

  defp render(text) do
    MDEx.new(
      markdown: text,
      extension: [table: true],
      render: [unsafe: false, escape: true, hardbreaks: true],
      syntax_highlight: nil,
      sanitize: Document.default_sanitize_options()
    )
    |> Document.append_steps(
      demote_headings: fn doc ->
        Document.update_nodes(doc, MDEx.Heading, &%{&1 | level: min(&1.level + 2, 6)})
      end
    )
    |> MDEx.to_html()
    |> case do
      {:ok, html} -> Phoenix.HTML.raw(html)
      {:error, _reason} -> text
    end
  end
end
