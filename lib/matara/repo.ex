defmodule Matara.Repo do
  use Ecto.Repo,
    otp_app: :matara,
    adapter: Ecto.Adapters.Postgres
end
