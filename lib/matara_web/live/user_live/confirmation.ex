defmodule MataraWeb.UserLive.Confirmation do
  @moduledoc false
  use MataraWeb, :live_view

  alias Matara.Accounts
  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.Components.MishkaAlert
  alias MataraWeb.Components.MishkaButton
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.MishkaTypography

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} socket={@socket}>
      <PageContainer.page_container>
        <MishkaCard.mishka_card
          padding="extra_large"
          rounded="medium"
          class="mx-auto max-w-sm space-y-(--panel-gap)"
          aria-labelledby="confirmation-title"
        >
          <MishkaTypography.mishka_h1
            id="confirmation-title"
            size="text-3xl md:text-4xl"
            font_weight="font-extrabold"
            class="leading-tight wrap-anywhere text-center"
          >
            Welcome {@user.email}
          </MishkaTypography.mishka_h1>

          <.form
            for={@form}
            id={if(@user.confirmed_at, do: "login_form", else: "confirmation_form")}
            phx-mounted={JS.focus_first()}
            phx-submit="submit"
            action={
              if(@user.confirmed_at, do: ~p"/users/log-in", else: ~p"/users/log-in?_action=confirmed")
            }
            phx-trigger-action={@trigger_submit}
          >
            <input type="hidden" name={@form[:token].name} value={@form[:token].value} />
            <MishkaButton.mishka_button
              rounded="rounded-control"
              type="submit"
              name={if(offer_remember_me?(@user, @current_scope), do: @form[:remember_me].name)}
              value={if(offer_remember_me?(@user, @current_scope), do: "true")}
              phx-disable-with={submitting_label(@user)}
              variant="default"
              color="primary"
              full_width
            >
              {primary_label(@user, @current_scope)}
            </MishkaButton.mishka_button>
            <MishkaButton.mishka_button
              :if={offer_remember_me?(@user, @current_scope)}
              rounded="rounded-control"
              type="submit"
              phx-disable-with={submitting_label(@user)}
              variant="outline"
              color="primary"
              full_width
              class="mt-2"
            >
              {if(@user.confirmed_at,
                do: "Log me in only this time",
                else: "Confirm and log in only this time"
              )}
            </MishkaButton.mishka_button>
          </.form>

          <MishkaAlert.mishka_alert
            :if={!@user.confirmed_at}
            variant="base"
            rounded="rounded-(--panel-radius)"
          >
            You can set a password in your account settings.
          </MishkaAlert.mishka_alert>
        </MishkaCard.mishka_card>
      </PageContainer.page_container>
    </Layouts.app>
    """
  end

  defp offer_remember_me?(user, current_scope), do: !user.confirmed_at || !current_scope

  defp primary_label(%{confirmed_at: nil}, _scope), do: "Confirm and stay logged in"

  defp primary_label(_user, current_scope) do
    if current_scope, do: "Log in", else: "Keep me logged in on this device"
  end

  defp submitting_label(%{confirmed_at: nil}), do: "Confirming..."
  defp submitting_label(_user), do: "Logging in..."

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    if user = Accounts.get_user_by_magic_link_token(token) do
      form = to_form(%{"token" => token}, as: "user")

      {:ok, assign(socket, user: user, form: form, trigger_submit: false),
       temporary_assigns: [form: nil]}
    else
      {:ok,
       socket
       |> put_flash(:error, "Magic link is invalid or it has expired.")
       |> push_navigate(to: ~p"/users/log-in")}
    end
  end

  @impl true
  def handle_event("submit", %{"user" => params}, socket) do
    {:noreply, assign(socket, form: to_form(params, as: "user"), trigger_submit: true)}
  end
end
