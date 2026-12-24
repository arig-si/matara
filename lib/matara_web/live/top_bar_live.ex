defmodule MataraWeb.TopBarLive do
  @moduledoc """
  The top bar of the new UI, nested in every page.
  """

  use MataraWeb, :live_view

  alias Matara.Extensions

  on_mount {MataraWeb.UserAuth, :mount_current_scope}

  @impl true
  def mount(_params, session, socket) do
    signed_in? = match?(%{user: %{}}, socket.assigns.current_scope)
    if signed_in? and connected?(socket), do: Extensions.subscribe_to_faults()
    faults = if signed_in?, do: Extensions.faults(), else: []

    {:ok, assign(socket, section: session["section"], faults: faults), layout: false}
  end

  @impl true
  def handle_info({:extension_faults, faults}, socket),
    do: {:noreply, assign(socket, faults: faults)}

  @impl true
  def render(assigns) do
    ~H"""
    <LiveSvelte.svelte
      name="AppTopBar"
      id="app-top-bar-view"
      props={
        %{
          links: links(@current_scope, @section),
          faults: @faults,
          email: email(@current_scope),
          homeHref: ~p"/",
          accountHref: ~p"/users/settings",
          logInHref: ~p"/users/log-in",
          logOutAction: ~p"/users/log-out"
        }
      }
      socket={@socket}
    />
    """
  end

  defp links(%{user: %{}}, section) do
    for {key, label, href} <- sections() do
      %{label: label, href: href, current: key == section}
    end
  end

  defp links(_scope, _section), do: []

  defp sections do
    [
      {"orders", "Work Orders", ~p"/orders"},
      {"floors", "Floors", ~p"/floors"},
      {"settings", "Settings", ~p"/settings"}
    ]
  end

  defp email(%{user: %{email: email}}), do: email
  defp email(_scope), do: nil
end
