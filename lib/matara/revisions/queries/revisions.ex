defmodule Matara.Revisions.Queries.Revisions do
  import Ecto.Query

  alias Matara.{Floors, Repo}
  alias Matara.Access.Scope
  alias Matara.Revisions.{Revision, Station, StationGroup}

  def visible_revisions(%Scope{kind: kind}) when kind in [:person, :runtime, :system],
    do: Revision

  def visible_revisions(%Scope{kind: :runner, station_id: id}) do
    revisions = from station in Station, where: station.id == ^id, select: station.revision_id
    from rev in Revision, where: rev.id in subquery(revisions)
  end

  def fetch_visible_floor(%Scope{kind: :runner} = scope, floor_id) do
    with {:ok, floor} <- Floors.fetch_floor(floor_id) do
      if Repo.exists?(from rev in visible_revisions(scope), where: rev.floor_id == ^floor_id),
        do: {:ok, floor},
        else: {:error, :not_found}
    end
  end

  def fetch_visible_floor(%Scope{kind: kind}, floor_id) when kind in [:person, :runtime, :system],
    do: Floors.fetch_floor(floor_id)

  def visible_floor_ids(scope), do: from(rev in visible_revisions(scope), select: rev.floor_id)

  def fetch_floor_revision(floor_id, revision_id) do
    Repo.fetch(from(rev in Revision, where: rev.floor_id == ^floor_id), revision_id)
  end

  def revision_numbers(revision_ids) do
    Repo.all(from rev in Revision, where: rev.id in ^revision_ids, select: {rev.id, rev.number})
    |> Map.new()
  end

  def visible_revision_ids(scope, floor_ids) do
    Repo.all(
      from rev in visible_revisions(scope),
        where: rev.floor_id in ^floor_ids,
        select: {rev.floor_id, rev.id}
    )
    |> Map.new()
  end

  def in_revision(schema, revision_id) do
    from row in schema, where: row.revision_id == ^revision_id
  end

  def all_groups_rooted?(revision_id) do
    groups = in_revision(StationGroup, revision_id)
    not Repo.exists?(from group in groups, where: is_nil(group.root_station_id))
  end
end
