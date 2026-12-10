defmodule Matara.Repo do
  use Ecto.Repo,
    otp_app: :matara,
    adapter: Ecto.Adapters.Postgres

  alias Matara.Input

  def fetch(query, id) do
    with {:ok, id} <- Input.parse_uuid(id),
         record when not is_nil(record) <- get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc "`get!/2` for an id from outside: a text that is not a UUID is not found."
  def get_uuid!(query, id) do
    case Input.parse_uuid(id) do
      {:ok, id} -> get!(query, id)
      :error -> raise Ecto.NoResultsError, queryable: query
    end
  end
end
