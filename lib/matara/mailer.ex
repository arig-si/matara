defmodule Matara.Mailer do
  @moduledoc false
  use Swoosh.Mailer, otp_app: :matara

  def enabled?, do: Application.fetch_env!(:matara, :email_enabled)
end
