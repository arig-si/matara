defmodule MataraWeb.UserLive.Login do
  @moduledoc false
  use MataraWeb, :live_view

  alias Matara.Accounts
  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.Components.MishkaAlert
  alias MataraWeb.Components.MishkaButton
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.MishkaDivider
  alias MataraWeb.Components.MishkaEmailField
  alias MataraWeb.Components.MishkaPasswordField
  alias MataraWeb.Components.MishkaTypography

  @dev_routes Application.compile_env(:matara, :dev_routes)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} socket={@socket}>
      <PageContainer.page_container>
        <MishkaCard.mishka_card
          padding="extra_large"
          rounded="medium"
          class="mx-auto max-w-sm space-y-(--panel-gap)"
          aria-labelledby="login-title"
        >
          <header class="space-y-2 text-center">
            <MishkaTypography.mishka_h1
              id="login-title"
              size="text-3xl md:text-4xl"
              font_weight="font-extrabold"
              class="leading-tight"
            >
              Log in
            </MishkaTypography.mishka_h1>
            <p :if={@current_scope} class="text-(--muted)">
              You need to reauthenticate to perform sensitive actions on your account.
            </p>
          </header>

          <.form
            for={@form}
            id="login_form_password"
            action={~p"/users/log-in"}
            class="space-y-3"
            phx-submit="submit_password"
            phx-trigger-action={@trigger_submit}
          >
            <MishkaEmailField.mishka_email_field
              rounded="small"
              readonly={!!@current_scope}
              field={@form[:email]}
              label="Email"
              autocomplete="username"
              spellcheck="false"
              required
              phx-mounted={JS.focus()}
            />
            <MishkaPasswordField.mishka_password_field
              rounded="small"
              field={@form[:password]}
              value=""
              label="Password"
              autocomplete="current-password"
              spellcheck="false"
              required
            />
            <MishkaButton.mishka_button
              rounded="rounded-control"
              type="submit"
              variant="default"
              color="primary"
              full_width
              name={@form[:remember_me].name}
              value="true"
            >
              Log in and stay logged in <span aria-hidden="true">→</span>
            </MishkaButton.mishka_button>
            <MishkaButton.mishka_button
              rounded="rounded-control"
              type="submit"
              variant="outline"
              color="primary"
              full_width
            >
              Log in only this time
            </MishkaButton.mishka_button>
          </.form>

          <MishkaDivider.mishka_divider>
            <:text>or</:text>
          </MishkaDivider.mishka_divider>

          <.form
            for={@form}
            id="login_form_magic"
            action={~p"/users/log-in"}
            class="space-y-3"
            phx-submit="submit_magic"
          >
            <MishkaEmailField.mishka_email_field
              rounded="small"
              readonly={!!@current_scope}
              id="magic_link_email"
              field={@form[:email]}
              label="Email"
              autocomplete="username"
              spellcheck="false"
              required
            />
            <MishkaButton.mishka_button
              rounded="rounded-control"
              type="submit"
              variant="default"
              color="primary"
              full_width
            >
              Log in with email <span aria-hidden="true">→</span>
            </MishkaButton.mishka_button>
          </.form>

          <MishkaAlert.mishka_alert
            :if={mailbox_available?()}
            variant="base"
            rounded="rounded-(--panel-radius)"
            title="Development mailbox"
          >
            <.link href="/dev/mailbox" class="theme-link">View sign-in emails</.link>
          </MishkaAlert.mishka_alert>
        </MishkaCard.mishka_card>
      </PageContainer.page_container>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    email =
      Phoenix.Flash.get(socket.assigns.flash, :email) ||
        get_in(socket.assigns, [:current_scope, Access.key(:user), Access.key(:email)])

    form = to_form(%{"email" => email}, as: "user")

    {:ok, assign(socket, form: form, trigger_submit: false)}
  end

  @impl true
  def handle_event("submit_password", _params, socket) do
    {:noreply, assign(socket, :trigger_submit, true)}
  end

  def handle_event("submit_magic", %{"user" => %{"email" => email}}, socket) do
    if user = Accounts.get_user_by_email(email) do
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

  defp mailbox_available? do
    @dev_routes &&
      Application.get_env(:matara, Matara.Mailer)[:adapter] == Swoosh.Adapters.Local
  end
end
