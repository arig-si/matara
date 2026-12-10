defmodule Matara.Revisions.Queries.Revisions do
  @moduledoc false
  import Ecto.Query

  alias Matara.Access.Scope
  alias Matara.Floors
  alias Matara.Input
  alias Matara.Repo
  alias Matara.Revisions.Revision
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup

  def revisions, do: from(rev in Revision)

  def visible_revisions(%Scope{kind: kind}) when kind in [:user, :runtime, :system], do: Revision

  def visible_revisions(%Scope{kind: :runner, station_id: id}) do
    revisions = from station in Station, where: station.id == ^id, select: station.revision_id
    from rev in Revision, where: rev.id in subquery(revisions)
  end

  def floor_visible?(scope, floor_id) do
    case Input.parse_uuid(floor_id) do
      {:ok, id} -> Floors.floor_exists?(id) and revision_visible_on?(scope, id)
      :error -> false
    end
  end

  defp revision_visible_on?(%Scope{kind: :runner} = scope, floor_id),
    do: Repo.exists?(from rev in visible_revisions(scope), where: rev.floor_id == ^floor_id)

  defp revision_visible_on?(%Scope{kind: kind}, _floor_id)
       when kind in [:user, :runtime, :system], do: true

  def visible_floor_ids(scope), do: from(rev in visible_revisions(scope), select: rev.floor_id)

  def fetch_floor_revision_by_number(scope, floor_id, number) do
    query = from rev in visible_revisions(scope), where: rev.floor_id == ^floor_id

    case Repo.one(from rev in query, where: rev.number == ^number) do
      nil -> {:error, :not_found}
      revision -> {:ok, revision}
    end
  end

  def floor_revision_tabs(scope, floor_id, selected_number, limit) do
    query =
      from rev in visible_revisions(scope),
        where: rev.floor_id == ^floor_id,
        select: %{id: rev.id, number: rev.number, frozen: rev.frozen}

    {newest, rest} =
      query
      |> order_by([rev], desc: rev.number)
      |> limit(^(limit + 1))
      |> Repo.all()
      |> Enum.split(limit)

    selected = Enum.find(newest, &(&1.number == selected_number))

    older =
      if selected || is_nil(selected_number),
        do: [],
        else: Repo.all(from rev in query, where: rev.number == ^selected_number)

    %{data: newest ++ older, more?: rest != []}
  end

  def revision_numbers(revision_ids) do
    from(rev in Revision, where: rev.id in ^revision_ids, select: {rev.id, rev.number})
    |> Repo.all()
    |> Map.new()
  end

  def revision_counts(floor_ids) do
    from(rev in Revision,
      where: rev.floor_id in ^floor_ids,
      group_by: rev.floor_id,
      select: {rev.floor_id, count(rev.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  def visible_revision_ids(scope, floor_ids) do
    from(rev in visible_revisions(scope),
      where: rev.floor_id in ^floor_ids,
      select: {rev.floor_id, rev.id}
    )
    |> Repo.all()
    |> Map.new()
  end

  def revision_topology(revision_id) do
    floor =
      Repo.one!(
        from f in Floors.floors_including_deleted(),
          join: r in Revision,
          on: r.floor_id == f.id,
          where: r.id == ^revision_id,
          select: %{id: f.id, name: f.name, revision: r.number}
      )

    groups =
      Repo.all(
        from g in StationGroup,
          where: g.revision_id == ^revision_id,
          order_by: [g.position, g.name, g.id],
          select: map(g, [:id, :parent_group_id, :root_station_id, :name])
      )

    stations =
      Repo.all(
        from s in Station,
          where: s.revision_id == ^revision_id,
          order_by: [s.position, s.name, s.id],
          select: %{
            id: s.id,
            group_id: s.group_id,
            name: coalesce(fragment("nullif(?, '')", s.title), s.name)
          }
      )

    %{
      floor: floor,
      groups: Enum.group_by(groups, & &1.parent_group_id),
      stations: Enum.group_by(stations, & &1.group_id),
      names: Map.new(stations, &{&1.id, &1.name})
    }
  end

  def in_revision(schema, revision_id) do
    from row in schema, where: row.revision_id == ^revision_id
  end

  def all_groups_rooted?(revision_id) do
    groups = in_revision(StationGroup, revision_id)
    not Repo.exists?(from group in groups, where: is_nil(group.root_station_id))
  end
end
