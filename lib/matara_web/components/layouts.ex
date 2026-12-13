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
  alias MataraWeb.TopBarLive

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
      <MishkaAlert.mishka_flash_group flash={@flash} position="bottom_right" />
      {render_slot(@inner_block)}
    </main>
    """
  end

  @doc """
  The layout of a page of the new UI: the top bar, the flash as toasts and the page's
  content. Its LiveView sets the `svelte_root` root layout.
  """
  attr :flash, :map, required: true
  attr :socket, :any, required: true
  attr :section, :atom, default: nil

  slot :inner_block, required: true

  def shell(assigns) do
    ~H"""
    {live_render(@socket, TopBarLive,
      id: "app-top-bar",
      container: {:div, class: "contents"},
      session: %{"section" => to_string(@section)}
    )}

    <main id="main-content">
      <LiveSvelte.svelte
        name="PageNotices"
        id="page-notices"
        props={%{flash: @flash}}
        socket={@socket}
      />
      {render_slot(@inner_block)}
    </main>
    """
  end
end
