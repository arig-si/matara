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
  alias MataraWeb.AppTopBarLive
  alias MataraWeb.Components.MishkaAlert

  embed_templates "layouts/*"

  @doc """
  Renders your app layout.

  This function is typically invoked from every template,
  and it often contains your application menu, sidebar,
  or similar.

  ## Examples

      <Layouts.app flash={@flash} socket={@socket} section={:orders}>
        <h1>Content</h1>
      </Layouts.app>

  """
  attr :flash, :map, required: true, doc: "the map of flash messages"

  attr :socket, :any, required: true, doc: "the page's socket, which the top bar nests under"
  attr :section, :atom, default: nil
  attr :top_nav, :boolean, default: true

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <%= if @top_nav do %>
      {live_render(@socket, AppTopBarLive,
        id: "app-top-bar",
        container: {:div, class: "contents"},
        session: %{"section" => to_string(@section)}
      )}
    <% end %>

    <main id="main-content">
      <MishkaAlert.mishka_flash_group flash={@flash} position="" class="flash-group" />
      {render_slot(@inner_block)}
    </main>
    """
  end
end
