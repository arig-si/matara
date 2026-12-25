defmodule Matara.Floors.Queries.Files do
  @moduledoc false
  import Ecto.Query
  import Matara.Access.Scope, only: [is_admin: 1]

  alias Matara.Access.Scope
  alias Matara.Floors.FloorFile

  def floor_file(floor_id, sha256, visible \\ & &1) do
    query = from file in FloorFile, as: :file, where: file.floor_id == ^floor_id
    from file in visible.(query), where: file.sha256 == ^sha256
  end

  def visible_files(query, scope, _attached_files) when is_admin(scope), do: query

  def visible_files(query, %Scope{kind: kind}, attached_files) when kind in [:user, :worker] do
    where(query, exists(subquery(attached_files)))
  end
end
