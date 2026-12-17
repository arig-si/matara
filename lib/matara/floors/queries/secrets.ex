defmodule Matara.Floors.Queries.Secrets do
  @moduledoc false
  import Ecto.Query

  alias Matara.Floors.Secret

  def rows(floor_id), do: from(secret in Secret, where: secret.floor_id == ^floor_id)
  def named_rows(floor_id, names), do: where(rows(floor_id), [secret], secret.name in ^names)
end
