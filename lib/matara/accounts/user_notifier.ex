defmodule Matara.Accounts.UserNotifier do
  @moduledoc false
  import Swoosh.Email

  alias Matara.Accounts.User
  alias Matara.Mailer

  # Delivers the email using the application mailer.
  defp deliver(recipient, subject, url, message, footer) do
    body = """

    ==============================

    Hi #{recipient},

    #{message}

    #{url}

    #{footer}

    ==============================
    """

    email =
      new()
      |> to(recipient)
      |> from({"Matara", "contact@example.com"})
      |> subject(subject)
      |> text_body(body)

    with {:ok, _metadata} <- Mailer.deliver(email) do
      {:ok, email}
    end
  end

  @doc """
  Deliver instructions to update a user email.
  """
  def deliver_update_email_instructions(user, url) do
    deliver(
      user.email,
      "Update email instructions",
      url,
      "You can change your email by visiting the URL below:",
      "If you didn't request this change, please ignore this."
    )
  end

  @doc """
  Deliver instructions to log in with a magic link.
  """
  def deliver_login_instructions(%User{confirmed_at: nil} = user, url) do
    deliver(
      user.email,
      "Confirmation instructions",
      url,
      "You can confirm your account by visiting the URL below:",
      "If you didn't create an account with us, please ignore this."
    )
  end

  def deliver_login_instructions(user, url) do
    deliver(
      user.email,
      "Log in instructions",
      url,
      "You can log into your account by visiting the URL below:",
      "If you didn't request this email, please ignore this."
    )
  end
end
