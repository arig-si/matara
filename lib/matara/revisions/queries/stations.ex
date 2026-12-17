defmodule Matara.Revisions.Queries.Stations do
  @moduledoc false
  import Ecto.Query
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2]

  alias Matara.Extensions.Extension
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup

  def stations, do: from(station in Station)

  def station_names(station_ids) do
    from(station in Station,
      where: station.id in ^station_ids,
      select: {station.id, station.name}
    )
  end

  def launch_details(station_ids) do
    from(station in Station,
      join: revision in assoc(station, :revision),
      where: station.id in ^station_ids,
      select:
        {station.id,
         %{
           name: station.name,
           profiles: station.profiles,
           setup: station.setup,
           extensions: station.extensions,
           revision_id: revision.id,
           revision_number: revision.number,
           floor_id: revision.floor_id,
           image:
             fragment(
               "CASE WHEN json_typeof(? #> '{docker,image}') = 'string' THEN ? #>> '{docker,image}' END",
               revision.runtime,
               revision.runtime
             )
         }}
    )
  end

  def station_counts(revision_ids) do
    from(station in Station,
      where: station.revision_id in ^revision_ids,
      group_by: station.revision_id,
      select: {station.revision_id, count(station.id)}
    )
  end

  def handoff_destinations(station, group) do
    station |> destinations(group) |> order_by([peer], [peer.position, peer.id])
  end

  def top_root_station_id(revision_id) do
    from group in in_revision(StationGroup, revision_id),
      where: is_nil(group.parent_group_id),
      select: group.root_station_id
  end

  def station_mcp_servers(revision_id) do
    from(station in in_revision(Station, revision_id),
      select: {station.name, station.mcp_servers}
    )
  end

  def first_missing_extension_reference(revision_id) do
    from [station, reference, extension] in extension_references(revision_id),
      where: is_nil(extension.identifier),
      order_by: [
        fragment("? COLLATE \"C\"", station.name),
        fragment("? COLLATE \"C\"", reference.identifier)
      ],
      limit: 1,
      select: {station.name, reference.identifier}
  end

  def extension_reference_status(revision_id) do
    from [_station, reference, extension] in extension_references(revision_id),
      group_by: [reference.identifier, extension.identifier],
      order_by: fragment("? COLLATE \"C\"", reference.identifier),
      select: %{identifier: reference.identifier, registered: not is_nil(extension.identifier)}
  end

  def revision_stations(revision_id) do
    from station in in_revision(Station, revision_id),
      order_by: [station.position, station.name, station.id],
      select: %{
        id: station.id,
        group_id: station.group_id,
        name: station.name,
        title: station.title,
        job: station.job,
        skills: station.skills,
        profiles: station.profiles
      }
  end

  def revision_groups(revision_id) do
    from group in in_revision(StationGroup, revision_id),
      order_by: [group.position, group.name, group.id],
      select: map(group, [:id, :name, :parent_group_id, :root_station_id])
  end

  def extension_references(revision_id) do
    from station in Station,
      where: station.revision_id == ^revision_id,
      inner_lateral_join:
        reference in fragment("(SELECT jsonb_object_keys(?) AS identifier)", station.extensions),
      on: true,
      left_join: extension in Extension,
      on: extension.identifier == reference.identifier
  end

  defp destinations(station, %{root_station_id: root_id} = group) when station.id == root_id do
    from peer in in_revision(Station, station.revision_id),
      join: target in StationGroup,
      on: target.id == peer.group_id,
      where:
        (peer.group_id == ^group.id and peer.id != ^station.id) or
          (target.parent_group_id == ^group.id and target.root_station_id == peer.id)
  end

  defp destinations(_station, _group), do: from(station in Station, where: false)
end
