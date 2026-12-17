defmodule Matara.Floors.Queries.Floors do
  @moduledoc false
  import Ecto.Query

  alias Matara.Floors.Floor

  def floors, do: from(floor in Floor, where: is_nil(floor.deleted_at))

  def floors_including_deleted, do: from(floor in Floor)

  def deleted_floors, do: from(floor in Floor, where: not is_nil(floor.deleted_at))

  def names(ids),
    do: from(floor in Floor, where: floor.id in ^ids, select: {floor.id, floor.name})

  def locked(query, :update), do: lock(query, "FOR UPDATE")
  def locked(query, :key_share), do: lock(query, "FOR KEY SHARE")
end
