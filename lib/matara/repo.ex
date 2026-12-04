defmodule Matara.Repo do
  use Ecto.Repo,
    otp_app: :matara,
    adapter: Ecto.Adapters.Postgres

  alias Matara.Work.Input

  def fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end
end
