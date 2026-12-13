defmodule MataraWeb.TopBarLive do
  @moduledoc """
  The top bar of the new UI, nested in every page. It keeps the count of Work Orders
  that need the user up to date on its own.
  """

  use MataraWeb, :live_view

  alias Matara.CrossContext

  on_mount {MataraWeb.UserAuth, :mount_current_scope}

  @sections ["orders", "floors"]

  @impl true
  def mount(_params, session, socket) do
    section = if session["section"] in @sections, do: session["section"]
    socket = assign(socket, section: section, needs_you_count: 0)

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
      props={%{section: @section, needsYou: @needs_you_count, email: email(@current_scope)}}
      socket={@socket}
    />
    """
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
