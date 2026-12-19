defmodule Matara.Repo do
  use Ecto.Repo,
    otp_app: :matara,
    adapter: Ecto.Adapters.Postgres

  def fetch(query, id) do
    case get(query, id) do
      nil -> {:error, :not_found}
      record -> {:ok, record}
    end
  end
end
