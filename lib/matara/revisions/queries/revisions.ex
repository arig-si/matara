defmodule Matara.Revisions.Queries.Revisions do
  @moduledoc false
  import Ecto.Query

  alias Matara.Floors.Queries.Floors, as: FloorQueries
  alias Matara.Revisions.Revision
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup

  def revisions, do: from(rev in Revision)

  def floor_revisions(floor_id), do: from(rev in Revision, where: rev.floor_id == ^floor_id)

  def floor_revision_by_number(floor_id, number),
    do: from(rev in floor_revisions(floor_id), where: rev.number == ^number)

  def floor_revision_tabs(floor_id),
    do:
      from(rev in floor_revisions(floor_id),
        select: %{id: rev.id, number: rev.number, frozen: rev.frozen}
      )

  def revision_numbers(revision_ids),
    do: from(rev in Revision, where: rev.id in ^revision_ids, select: {rev.id, rev.number})

  def revision_counts(floor_ids) do
    from(rev in Revision,
      where: rev.floor_id in ^floor_ids,
      group_by: rev.floor_id,
      select: {rev.floor_id, count(rev.id)}
    )
  end

  def topology_floor(revision_id) do
    from f in FloorQueries.floors_including_deleted(),
      join: r in Revision,
      on: r.floor_id == f.id,
      where: r.id == ^revision_id,
      select: %{id: f.id, name: f.name, revision: r.number}
  end

  def topology_groups(revision_id) do
    from g in StationGroup,
      where: g.revision_id == ^revision_id,
      order_by: [g.position, g.name, g.id],
      select: map(g, [:id, :parent_group_id, :root_station_id, :name])
  end

  def topology_stations(revision_id) do
    from s in Station,
      where: s.revision_id == ^revision_id,
      order_by: [s.position, s.name, s.id],
      select: %{
        id: s.id,
        group_id: s.group_id,
        name: coalesce(fragment("nullif(?, '')", s.title), s.name)
      }
  end

  def in_revision(schema, revision_id) do
    from row in schema, where: row.revision_id == ^revision_id
  end

  def unrooted_groups(revision_id) do
    from group in in_revision(StationGroup, revision_id), where: is_nil(group.root_station_id)
  end
end
