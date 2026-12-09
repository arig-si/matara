defmodule MataraWeb.Components.Layouts.TopNav do
  @moduledoc false
  use MataraWeb, :html

  alias MataraWeb.Components.{MishkaBadge, MishkaButton, MishkaNavbar}

  attr :current_scope, :map, default: nil
  attr :section, :atom, default: nil
  attr :needs_you_count, :integer, default: 0

  def top_nav(assigns) do
    ~H"""
    <header class="site-header">
      <MishkaNavbar.mishka_navbar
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
            <MishkaBadge.mishka_badge
              :if={@needs_you_count > 0}
              variant="site-nav-count"
              content_class="site-nav-count-label"
              aria-label={"Needs you: #{@needs_you_count}"}
            >
              {@needs_you_count}
            </MishkaBadge.mishka_badge>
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
      </MishkaNavbar.mishka_navbar>
    </header>
    """
  end

  defp theme_toggle(assigns) do
    ~H"""
    <div
      id="site-theme"
      class="site-theme"
      role="group"
      aria-label="Theme"
      phx-mounted={JS.dispatch("matara:sync-theme")}
      phx-update="ignore"
    >
      <MishkaButton.mishka_button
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
      </MishkaButton.mishka_button>
    </div>
    """
  end
end
