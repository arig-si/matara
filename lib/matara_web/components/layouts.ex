defmodule MataraWeb.Layouts do
  @moduledoc """
  This module holds layouts and related functionality
  used by your application.
  """
  use MataraWeb, :html

  # Embed all files in layouts/* within this module.
  # The default root.html.heex file contains the HTML
  # skeleton of your application, namely HTML headers
  # and other static content.
  alias MataraWeb.Components.Layouts.TopNav
  alias MataraWeb.Components.MishkaAlert

  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash} needs_you_count={@needs_you_count}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :current_scope, :map,
    default: nil,
    doc: "the current [scope](https://phoenix.hexdocs.pm/scopes.html)"

  attr :section, :atom, default: nil
  attr :needs_you_count, :integer, default: 0
  attr :top_nav, :boolean, default: true

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <TopNav.top_nav
      :if={@top_nav}
      current_scope={@current_scope}
      section={@section}
      needs_you_count={@needs_you_count}
    />

    <main id="main-content">
      <MishkaAlert.mishka_flash_group flash={@flash} position="" class="flash-group" />
      {render_slot(@inner_block)}
    </main>
    """
  end
end
