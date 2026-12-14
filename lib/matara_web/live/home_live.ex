defmodule MataraWeb.HomeLive do
  @moduledoc """
  The home page. A visitor is sent to the log in page.
  """

  use MataraWeb, :live_view

  @impl true
  def mount(_params, _session, %{assigns: %{current_scope: nil}} = socket),
    do: {:ok, push_navigate(socket, to: ~p"/users/log-in")}

  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket}>
      <LiveSvelte.svelte
        name="Home"
        id="home"
        props={%{floorsHref: ~p"/floors", ordersHref: ~p"/orders"}}
        socket={@socket}
      />
    </Layouts.shell>
    """
  end
end
