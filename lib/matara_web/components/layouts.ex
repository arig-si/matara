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
      <.flash_group flash={@flash} />
      {render_slot(@inner_block)}
    </main>
    """
  end

  @doc """
  Shows the flash group with standard titles and content.

  ## Examples

      <.flash_group flash={@flash} />
  """
  attr :flash, :map, required: true, doc: "the map of flash messages"
  attr :id, :string, default: "flash-group", doc: "the optional id of flash container"

  def flash_group(assigns) do
    ~H"""
    <div id={@id} class="flash-group" aria-live="polite">
      <.flash kind={:info} flash={@flash} />
      <.flash kind={:error} flash={@flash} />

      <.flash
        :for={
          {id, title} <- [
            {"client-error", gettext("We can't find the internet")},
            {"server-error", gettext("Something went wrong!")}
          ]
        }
        id={id}
        kind={:error}
        title={title}
        phx-disconnected={
          selector = ".phx-#{id} ##{id}"
          show(selector) |> JS.remove_attribute("hidden", to: selector)
        }
        phx-connected={hide("##{id}") |> JS.set_attribute({"hidden", ""})}
        hidden
      >
        {gettext("Attempting to reconnect")}
        <.icon name="hero-arrow-path" class="ml-1 size-3 motion-safe:animate-spin" />
      </.flash>
    </div>
    """
  end
end
