defmodule Matara.Floors.Queries.Floors do
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]

  alias Matara.Floors.Floor
  alias Matara.Repo

  def subscribe, do: Phoenix.PubSub.subscribe(Matara.PubSub, floors_topic())

  def floors_topic, do: "floors"

  def fetch_floor(id), do: fetch(floors(), id)

  def floor_exists?(id), do: Repo.exists?(from floor in floors(), where: floor.id == ^id)

  def lock_floor(id, :update), do: fetch(lock(floors(), "FOR UPDATE"), id)
  def lock_floor(id, :key_share), do: fetch(lock(floors(), "FOR KEY SHARE"), id)

  def floors, do: from(floor in Floor, where: is_nil(floor.deleted_at))

  def floors_including_deleted, do: from(floor in Floor)

  def deleted_floors, do: from(floor in Floor, where: not is_nil(floor.deleted_at))

  def floor_projection(floor, default_number),
    do: %{
      id: floor.id,
      name: floor.name,
      top_group_name: floor.top_group_name,
      default_revision_id: floor.default_revision_id,
      default_revision_number: default_number
    }
end
