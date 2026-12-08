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
  alias MataraWeb.Components.{Badge, Button, Navbar}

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
  attr :needs_you_count, :integer, required: true

  slot :inner_block, required: true

  def app(assigns) do
    ~H"""
    <header class="site-header">
      <Navbar.navbar
        id="site-navigation"
        aria-label="Main navigation"
        variant="site-navbar"
        padding="none"
        border="none"
        nav_wrapper_class="site-nav"
      >
        <.link href={~p"/"} class="site-brand">Matara</.link>
        <div :if={@current_scope} class="site-nav-pages">
          <.link navigate={~p"/orders"} aria-current={@section == :orders && "page"}>
            Work Orders
            <Badge.badge
              :if={@needs_you_count > 0}
              variant="site-nav-count"
              content_class="site-nav-count-label"
              aria-label={"Needs you: #{@needs_you_count}"}
            >
              {@needs_you_count}
            </Badge.badge>
          </.link>
          <.link navigate={~p"/floors"} aria-current={@section == :floors && "page"}>
            Floors
          </.link>
        </div>
        <.theme_toggle />
        <details :if={@current_scope} class="site-account">
          <summary aria-label="Account">
            {String.first(@current_scope.user.email) |> String.upcase()}
          </summary>
          <div class="site-account-menu">
            <span class="theme-label">{@current_scope.user.email}</span>
            <.link navigate={~p"/users/settings"}>Settings</.link>
            <.link href={~p"/users/log-out"} method="delete">Log out</.link>
          </div>
        </details>
        <.link :if={!@current_scope} navigate={~p"/users/log-in"} class="site-sign-in">
          Log in
        </.link>
      </Navbar.navbar>
    </header>

    <main id="main-content" class="site-content">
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
    <div id={@id} aria-live="polite">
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

  @doc "Renders the browser-local theme controls."
  def theme_toggle(assigns) do
    ~H"""
    <div
      id="site-theme"
      class="site-theme"
      role="group"
      aria-label="Theme"
      phx-mounted={JS.dispatch("matara:sync-theme")}
      phx-update="ignore"
    >
      <Button.button
        :for={{theme, label} <- [{"light", "Office"}, {"dark", "Factory"}]}
        type="button"
        variant="site-theme-choice"
        rounded="none"
        border="none"
        size=""
        aria-pressed="false"
        data-theme-choice={theme}
      >
        {label}
      </Button.button>
    </div>
    """
  end
end
