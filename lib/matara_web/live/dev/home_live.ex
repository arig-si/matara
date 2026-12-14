defmodule MataraWeb.Dev.HomeLive do
  @moduledoc """
  The home page of the new UI, at a development route until it takes over the real one.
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
            floorsHref: "/dev/floors",
            ordersHref: "/dev/orders",
            logInHref: "/dev/users/log-in"
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end
end
