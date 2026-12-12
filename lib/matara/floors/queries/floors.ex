defmodule Matara.Floors.Queries.Floors do
  @moduledoc false
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]

  alias Matara.Floors.Floor
  alias Matara.Repo

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, floors_topic())

  def floors_topic, do: "floors"

  def fetch_floor(id), do: fetch(floors(), id)

  def floor_exists?(id), do: Repo.exists?(from floor in floors(), where: floor.id == ^id)

  def floor_deleted?(id), do: match?({:ok, _}, fetch(deleted_floors(), id))

  def lock_floor(id, :update), do: fetch(lock(floors(), "FOR UPDATE"), id)
  def lock_floor(id, :key_share), do: fetch(lock(floors(), "FOR KEY SHARE"), id)

  def floor_names(ids),
    do:
      from(floor in Floor, where: floor.id in ^ids, select: {floor.id, floor.name})
      |> Repo.all()
      |> Map.new()

  def floors, do: from(floor in Floor, where: is_nil(floor.deleted_at))

  def floors_including_deleted, do: from(floor in Floor)

  def deleted_floors, do: from(floor in Floor, where: not is_nil(floor.deleted_at))
end
