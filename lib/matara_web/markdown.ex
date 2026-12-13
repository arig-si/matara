defmodule MataraWeb.Markdown do
  @moduledoc """
  Renders user-written markdown to sanitized HTML. Headings are moved two levels down
  so they sit under the page's own.
  """

  alias MDEx.Document

  def to_html(text) do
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
      {:ok, html} -> String.replace(html, "<a href=", ~s(<a target="_blank" href=))
      {:error, _reason} -> text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
    end
  end
end
