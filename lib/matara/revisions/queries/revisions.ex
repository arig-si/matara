defmodule Matara.Revisions.Queries.Revisions do
  import Ecto.Query

  alias Matara.Repo
  alias Matara.Access.Scope
  alias Matara.Revisions.{Revision, Station, StationGroup}

  def visible_revisions(%Scope{kind: kind}) when kind in [:person, :runtime, :system],
    do: Revision

  def visible_revisions(%Scope{kind: :runner, station_id: id}) do
    revisions = from station in Station, where: station.id == ^id, select: station.revision_id
    from rev in Revision, where: rev.id in subquery(revisions)
  end

  def fetch_floor_revision(floor_id, revision_id) do
    Repo.fetch(from(rev in Revision, where: rev.floor_id == ^floor_id), revision_id)
  end

  def in_revision(schema, revision_id) do
    from row in schema, where: row.revision_id == ^revision_id
  end

  def all_groups_rooted?(revision_id) do
    groups = in_revision(StationGroup, revision_id)
    not Repo.exists?(from group in groups, where: is_nil(group.root_station_id))
  end
end
