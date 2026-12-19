defmodule Matara.Floors.Queries.Secrets do
  @moduledoc false
  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Floors.Queries
  alias Matara.Floors.Secret

  def rows(floor_id), do: from(secret in Secret, where: secret.floor_id == ^floor_id)
  def named_rows(floor_id, names), do: where(rows(floor_id), [secret], secret.name in ^names)

  def readable_by(queryable, %Scope{kind: :user}, floor_id) do
    from secret in queryable,
      join: floor in ^Queries.Floors.floors(),
      on: floor.id == secret.floor_id,
      where: secret.floor_id == ^floor_id
  end

  def readable_by(queryable, _scope, _floor_id), do: where(queryable, false)
end
