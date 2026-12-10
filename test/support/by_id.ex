defmodule Matara.ByID do
  @moduledoc """
  The writes by id, for setting up a test: each reads the thing with `get_*!` and
  hands it to the context, as a controller does.
  """

  alias Matara.CrossContext
  alias Matara.Floors
  alias Matara.Revisions

  def rename_floor(scope, id, attrs),
    do: CrossContext.update_floor(scope, Floors.get_floor!(scope, id), attrs)

  def delete_floor(scope, id), do: CrossContext.delete_floor(scope, Floors.get_floor!(scope, id))

  @doc "Marks the Floor deleted without asking about its Work Orders."
  def mark_floor_deleted(scope, id), do: Floors.delete_floor(scope, Floors.get_floor!(scope, id))

  def delete_secret(scope, floor_id, name),
    do: Floors.delete_secret(scope, Floors.get_secret!(scope, floor_id, name))

  def update_revision(scope, id, attrs),
    do: Revisions.update_revision(scope, Revisions.get_revision!(scope, id), attrs)

  def create_group(scope, revision_id, attrs),
    do: Revisions.create_group(scope, put(attrs, :revision_id, revision_id))

  def update_group(scope, id, attrs),
    do: Revisions.update_group(scope, Revisions.get_group!(scope, id), attrs)

  def delete_group(scope, id), do: Revisions.delete_group(scope, Revisions.get_group!(scope, id))

  def create_station(scope, revision_id, attrs),
    do: Revisions.create_station(scope, put(attrs, :revision_id, revision_id))

  def update_station(scope, id, attrs),
    do: Revisions.update_station(scope, Revisions.get_station!(scope, id), attrs)

  def delete_station(scope, id),
    do: Revisions.delete_station(scope, Revisions.get_station!(scope, id))

  def put_skill(scope, revision_id, name, file),
    do: Revisions.create_skill(scope, %{revision_id: revision_id, name: name, file: file})

  def delete_skill(scope, revision_id, name),
    do: Revisions.delete_skill(scope, Revisions.get_skill!(scope, revision_id, name))

  # A changeset refuses a map with both atom and string keys.
  defp put(attrs, key, value) do
    if Enum.any?(Map.keys(attrs), &is_binary/1),
      do: Map.put(attrs, Atom.to_string(key), value),
      else: Map.put(attrs, key, value)
  end
end
