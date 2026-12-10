defmodule MataraWeb.UserLive.Settings do
  @moduledoc false
  use MataraWeb, :live_view

  alias Matara.Accounts
  alias MataraWeb.Components.Layouts.PageContainer
  alias MataraWeb.Components.MishkaButton
  alias MataraWeb.Components.MishkaCard
  alias MataraWeb.Components.MishkaEmailField
  alias MataraWeb.Components.MishkaPasswordField
  alias MataraWeb.Components.MishkaTypography

  on_mount {MataraWeb.UserAuth, :require_sudo_mode}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} socket={@socket}>
      <PageContainer.page_container>
        <header class="mb-(--panel-gap) space-y-2 text-center">
          <MishkaTypography.mishka_h1
            id="account-title"
            size="text-3xl md:text-4xl"
            font_weight="font-extrabold"
            class="leading-tight"
          >
            Account Settings
          </MishkaTypography.mishka_h1>
          <p class="text-(--muted)">
            Manage your account email address and password settings
          </p>
        </header>

        <MishkaCard.mishka_card
          padding="extra_large"
          rounded="medium"
          class="space-y-(--panel-gap)"
          aria-labelledby="account-title"
        >
          <.form
            class="space-y-3"
            for={@email_form}
            id="email_form"
            phx-submit="update_email"
            phx-change="validate_email"
          >
            <MishkaEmailField.mishka_email_field
              rounded="small"
              field={@email_form[:email]}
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
              phx-disable-with="Changing..."
            >Change Email</MishkaButton.mishka_button>
          </.form>

          <hr class="border-(--hairline)" />

          <.form
            for={@password_form}
            class="space-y-3"
            id="password_form"
            action={~p"/users/update-password"}
            method="post"
            phx-change="validate_password"
            phx-submit="update_password"
            phx-trigger-action={@trigger_submit}
          >
            <input
              name={@password_form[:email].name}
              type="hidden"
              id="hidden_user_email"
              spellcheck="false"
              value={@current_email}
            />
            <MishkaPasswordField.mishka_password_field
              rounded="small"
              field={@password_form[:password]}
              value=""
              label="New password"
              autocomplete="new-password"
              spellcheck="false"
              required
            />
            <MishkaPasswordField.mishka_password_field
              rounded="small"
              field={@password_form[:password_confirmation]}
              value=""
              label="Confirm new password"
              autocomplete="new-password"
              spellcheck="false"
            />
            <MishkaButton.mishka_button
              rounded="rounded-control"
              type="submit"
              variant="default"
              color="primary"
              phx-disable-with="Saving..."
            >
              Save Password
            </MishkaButton.mishka_button>
          </.form>
        </MishkaCard.mishka_card>
      </PageContainer.page_container>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    socket =
      case Accounts.update_user_email(socket.assigns.current_scope.user, token) do
        {:ok, _user} ->
          put_flash(socket, :info, "Email changed successfully.")

        {:error, _} ->
          put_flash(socket, :error, "Email change link is invalid or it has expired.")
      end

    {:ok, push_navigate(socket, to: ~p"/users/settings")}
  end

  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    email_changeset = Accounts.change_user_email(user, %{}, validate_unique: false)
    password_changeset = Accounts.change_user_password(user, %{}, hash_password: false)

    socket =
      socket
      |> assign(:current_email, user.email)
      |> assign(:email_form, to_form(email_changeset))
      |> assign(:password_form, to_form(password_changeset))
      |> assign(:trigger_submit, false)

    {:ok, socket}
  end

  @impl true
  def handle_event("validate_email", params, socket) do
    %{"user" => user_params} = params

    email_form =
      socket.assigns.current_scope.user
      |> Accounts.change_user_email(user_params, validate_unique: false)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, email_form: email_form)}
  end

  def handle_event("update_email", params, socket) do
    %{"user" => user_params} = params
    user = socket.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)

    case Accounts.change_user_email(user, user_params) do
      %{valid?: true} = changeset ->
        Accounts.deliver_user_update_email_instructions(
          Ecto.Changeset.apply_action!(changeset, :insert),
          user.email,
          &url(~p"/users/settings/confirm-email/#{&1}")
        )

        info = "A link to confirm your email change has been sent to the new address."
        {:noreply, put_flash(socket, :info, info)}

      changeset ->
        {:noreply, assign(socket, :email_form, to_form(changeset, action: :insert))}
    end
  end

  def handle_event("validate_password", params, socket) do
    %{"user" => user_params} = params

    password_form =
      socket.assigns.current_scope.user
      |> Accounts.change_user_password(user_params, hash_password: false)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, password_form: password_form)}
  end

  def handle_event("update_password", params, socket) do
    %{"user" => user_params} = params
    user = socket.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)

    case Accounts.change_user_password(user, user_params) do
      %{valid?: true} = changeset ->
        {:noreply, assign(socket, trigger_submit: true, password_form: to_form(changeset))}

      changeset ->
        {:noreply, assign(socket, password_form: to_form(changeset, action: :insert))}
    end
  end
end
