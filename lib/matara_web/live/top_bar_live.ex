defmodule MataraWeb.TopBarLive do
  @moduledoc """
  The top bar of the new UI, nested in every page. It keeps the count of Work Orders
  that need the user up to date on its own.
  """

  use MataraWeb, :live_view

  alias Matara.CrossContext

  on_mount {MataraWeb.UserAuth, :mount_current_scope}

  @impl true
  def mount(_params, session, socket) do
    socket = assign(socket, section: session["section"], needs_you_count: 0)

    {:ok, if(user?(socket), do: track_needs_you(socket), else: socket), layout: false}
  end

  @impl true
  def handle_info(:work_orders_changed, socket), do: {:noreply, refresh_count(socket)}
  def handle_info(_message, socket), do: {:noreply, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <LiveSvelte.svelte
      name="AppTopBar"
      id="app-top-bar-view"
      props={
        %{
          links: links(@current_scope, @section, @needs_you_count),
          email: email(@current_scope),
          homeHref: "/dev/home",
          settingsHref: "/dev/users/settings",
          logInHref: "/dev/users/log-in",
          logOutAction: ~p"/users/log-out"
        }
      }
      socket={@socket}
    />
    """
  end

  defp links(%{user: %{}}, section, needs_you_count) do
    for {key, label, href} <- sections() do
      count = if key == "orders", do: needs_you_count, else: 0

      %{label: label, href: href, current: key == section, count: count}
    end
  end

  defp links(_scope, _section, _needs_you_count), do: []

  defp sections do
    [{"orders", "Work Orders", "/dev/orders"}, {"floors", "Floors", "/dev/floors"}]
  end

  defp email(%{user: %{email: email}}), do: email
  defp email(_scope), do: nil

  defp user?(socket), do: match?(%{kind: :user}, socket.assigns.current_scope)

  defp track_needs_you(socket) do
    if connected?(socket), do: CrossContext.subscribe_orders()
    refresh_count(socket)
  end

  defp refresh_count(socket) do
    {:ok, count} = CrossContext.needs_you_order_count(socket.assigns.current_scope)
    assign(socket, :needs_you_count, count)
  end
end
