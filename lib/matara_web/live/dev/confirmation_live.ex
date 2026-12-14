defmodule MataraWeb.Dev.ConfirmationLive do
  @moduledoc """
  The page an emailed log in link opens, in the new UI, at a development route until it
  takes over the real one.
  """

  use MataraWeb, :live_view

  alias Matara.Accounts

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    if user = Accounts.get_user_by_magic_link_token(token) do
      {:ok,
       assign(socket,
         page_title: "Log in",
         email: user.email,
         token: token,
         confirmed?: !!user.confirmed_at
       ), temporary_assigns: [token: nil]}
    else
      {:ok,
       socket
       |> put_flash(:error, "Magic link is invalid or it has expired.")
       |> push_navigate(to: "/dev/users/log-in")}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket}>
      <LiveSvelte.svelte
        name="LogInConfirmation"
        id="log-in-confirmation"
        props={
          %{
            email: @email,
            token: @token,
            confirmed: @confirmed?,
            signedIn: !!@current_scope,
            logInAction: ~p"/users/log-in"
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end
end
