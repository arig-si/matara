defmodule MataraWeb.Components.Atoms.Markdown do
  @moduledoc false
  use Phoenix.Component

  attr :text, :string, required: true
  attr :id, :string, required: true
  attr :class, :any, default: nil
  attr :rest, :global

  def markdown(assigns) do
    assigns = assign(assigns, :html, Phoenix.HTML.raw(MataraWeb.Markdown.to_html(assigns.text)))

    ~H"""
    <div id={@id} class={["markdown-prose", @class]} {@rest}>{@html}</div>
    """
  end
end
