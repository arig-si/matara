defmodule MataraWeb.Dev.UserSettingsLive do
  @moduledoc """
  The account settings page of the new UI, at a development route until it takes over
  the real one.
  """

  use MataraWeb, :live_view

  import MataraWeb.ErrorMessages, only: [translate_error: 1]

  alias Matara.Accounts
  alias MataraWeb.FormProps

  on_mount {MataraWeb.UserAuth, :require_sudo_mode}

  @path "/dev/users/settings"

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    socket =
      case Accounts.update_user_email(socket.assigns.current_scope.user, token) do
        {:ok, _user} ->
          put_flash(socket, :info, "Email changed successfully.")

        {:error, _} ->
          put_flash(socket, :error, "Email change link is invalid or it has expired.")
      end

    {:ok, push_navigate(socket, to: @path)}
  end

  def mount(_params, _session, socket) do
    user = socket.assigns.current_scope.user
    email_changeset = Accounts.change_user_email(user, %{}, validate_unique: false)
    password_changeset = Accounts.change_user_password(user, %{}, hash_password: false)

    {:ok,
     assign(socket,
       page_title: "Account Settings",
       current_email: user.email,
       email_form: to_form(email_changeset),
       password_form: to_form(password_changeset),
       password_rules: password_rules(user),
       submit_password: false
     )}
  end

  @impl true
  def handle_event("validate_email", %{"user" => user_params}, socket) do
    email_form =
      socket.assigns.current_scope.user
      |> Accounts.change_user_email(user_params, validate_unique: false)
      |> Map.put(:action, :validate)
      |> to_form()

    {:noreply, assign(socket, email_form: email_form)}
  end

  def handle_event("update_email", %{"user" => user_params}, socket) do
    user = socket.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)

    case Accounts.change_user_email(user, user_params) do
      %{valid?: true} = changeset ->
        Accounts.deliver_user_update_email_instructions(
          Ecto.Changeset.apply_action!(changeset, :insert),
          user.email,
          &unverified_url(MataraWeb.Endpoint, "#{@path}/confirm-email/#{&1}")
        )

        info = "A link to confirm your email change has been sent to the new address."

        {:reply, %{},
         socket
         |> assign(email_form: to_form(changeset))
         |> put_flash(:info, info)}

      changeset ->
        {:reply, %{}, assign(socket, :email_form, to_form(changeset, action: :insert))}
    end
  end

  def handle_event("update_password", %{"user" => user_params}, socket) do
    user = socket.assigns.current_scope.user
    true = Accounts.sudo_mode?(user)

    case Accounts.change_user_password(user, user_params) do
      %{valid?: true} = changeset ->
        {:reply, %{},
         assign(socket, submit_password: true, password_form: errors_only(changeset))}

      changeset ->
        {:reply, %{}, assign(socket, password_form: errors_only(changeset))}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.shell flash={@flash} socket={@socket}>
      <LiveSvelte.svelte
        name="AccountSettings"
        id="account-settings"
        props={
          %{
            currentEmail: @current_email,
            email: FormProps.build(@email_form, [:email], echo: [:email]),
            password: FormProps.build(@password_form, [:password, :password_confirmation]),
            passwordRules: @password_rules,
            submitPassword: @submit_password,
            updatePasswordAction: ~p"/users/update-password"
          }
        }
        socket={@socket}
      />
    </Layouts.shell>
    """
  end

  defp errors_only(changeset),
    do: to_form(%{changeset | params: %{}, changes: %{}}, action: :insert)

  defp password_rules(user) do
    change = &Accounts.change_user_password(user, &1, hash_password: false)
    error = fn attrs, field -> translate_error(change.(attrs).errors[field]) end

    {:length, length} = Ecto.Changeset.validations(change.(%{}))[:password]

    %{
      min: length[:min],
      max: length[:max],
      tooShort: error.(%{"password" => String.duplicate("a", length[:min] - 1)}, :password),
      tooLong: error.(%{"password" => String.duplicate("a", length[:max] + 1)}, :password),
      mismatch:
        error.(%{"password" => "a", "password_confirmation" => "b"}, :password_confirmation)
    }
  end
end
