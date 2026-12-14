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
  alias MataraWeb.TopBarLive

  embed_templates "layouts/*"

  @doc """
  The layout of a page of the new UI: the top bar, the flash as toasts and the page's
  content.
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
