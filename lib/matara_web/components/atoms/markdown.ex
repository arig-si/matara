defmodule MataraWeb.Components.Atoms.Markdown do
  @moduledoc false
  use Phoenix.Component

  alias MDEx.Document

  attr :text, :string, required: true
  attr :id, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global

  def markdown(assigns) do
    assigns = assign(assigns, :html, render(assigns.text))

    ~H"""
    <div id={@id} class={["markdown-prose", @class]} {@rest}>{@html}</div>
    """
  end

  defp render(text) do
    [
      markdown: text,
      extension: [table: true, autolink: true],
      render: [unsafe: false, escape: true, hardbreaks: true],
      syntax_highlight: nil,
      sanitize: Document.default_sanitize_options()
    ]
    |> MDEx.new()
    |> Document.append_steps(
      demote_headings: fn doc ->
        Document.update_nodes(doc, MDEx.Heading, &%{&1 | level: min(&1.level + 2, 6)})
      end
    )
    |> MDEx.to_html()
    |> case do
      {:ok, html} ->
        html
        |> String.replace("<a href=", ~s(<a target="_blank" href=))
        |> Phoenix.HTML.raw()

      {:error, _reason} ->
        text
    end
  end
end
