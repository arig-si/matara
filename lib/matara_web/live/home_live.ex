defmodule MataraWeb.HomeLive do
  @moduledoc """
  The home page.
  """

  use MataraWeb, :live_view

  @impl true
  def mount(_params, _session, socket), do: {:ok, socket}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket}>
      <LiveSvelte.svelte
        name="Home"
        id="home"
        props={
          %{
            signedIn: !!@current_scope,
            floorsHref: ~p"/floors",
            ordersHref: ~p"/orders",
            logInHref: ~p"/users/log-in"
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end
end
