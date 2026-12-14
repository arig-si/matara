defmodule MataraWeb.UserLive.Login do
  @moduledoc """
  The log in page.
  """

  use MataraWeb, :live_view

  alias Matara.Accounts
  alias Matara.Accounts.User
  alias Matara.Mailer

  @dev_routes Application.compile_env(:matara, :dev_routes)

  @impl true
  def mount(_params, _session, socket) do
    email =
      Phoenix.Flash.get(socket.assigns.flash, :email) ||
        get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)])

    {:ok, assign(socket, page_title: "Log in", email: email || "")}
  end

  @impl true
  def handle_event("send-link", %{"email" => email}, socket) do
    with true <- Mailer.enabled?(),
         %User{} = user <- Accounts.get_user_by_email(email) do
      Accounts.deliver_login_instructions(
        user,
        &url(~p"/users/log-in/#{&1}")
      )
    end

    info =
      "If your email is in our system, you will receive instructions for logging in shortly."

    {:noreply,
     socket
     |> put_flash(:info, info)
     |> push_navigate(to: ~p"/users/log-in")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket}>
      <LiveSvelte.svelte
        name="LogIn"
        id="log-in"
        props={
          %{
            email: @email,
            signedIn: !!@current_scope,
            logInAction: ~p"/users/log-in",
            emailLogIn: Mailer.enabled?(),
            mailboxHref: if(mailbox_available?(), do: "/dev/mailbox")
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp mailbox_available? do
    @dev_routes &&
      Application.get_env(:matara, Mailer)[:adapter] == Swoosh.Adapters.Local
  end
end
