defmodule Matara.Revisions.Queries.Stations do
  @moduledoc false
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2, all_groups_rooted?: 1]

  alias Matara.Extensions.Extension
  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup

  def stations, do: from(station in Station)

  def station_names(station_ids) do
    from(station in Station,
      where: station.id in ^station_ids,
      select: {station.id, station.name}
    )
    |> Repo.all()
    |> Map.new()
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
    |> Repo.all()
    |> Map.new()
  end

  def station_counts(revision_ids) do
    from(station in Station,
      where: station.revision_id in ^revision_ids,
      group_by: station.revision_id,
      select: {station.revision_id, count(station.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  def find_station_id_for_handoff(revision_id, parent_station_id, target) do
    with {:ok, parent} <- fetch(in_revision(Station, revision_id), parent_station_id),
         {:ok, group} <- fetch(in_revision(StationGroup, revision_id), parent.group_id) do
      parent |> handoff_destinations(group) |> route_destination(revision_id, target)
    end
  end

  def handoff_destinations(station, group) do
    station |> destinations(group) |> order_by([peer], [peer.position, peer.id])
  end

  def find_top_root_station_id(revision_id) do
    groups = in_revision(StationGroup, revision_id)

    with true <- all_groups_rooted?(revision_id),
         station_id when not is_nil(station_id) <-
           Repo.one(
             from group in groups,
               where: is_nil(group.parent_group_id),
               select: group.root_station_id
           ) do
      {:ok, station_id}
    else
      _incomplete -> {:error, :conflict}
    end
  end

  def mcp_secret_references(revision_id) do
    stations =
      from(station in in_revision(Station, revision_id),
        select: {station.name, station.mcp_servers}
      )

    for_result =
      for {station, servers} <- Repo.all(stations),
          %{"headers" => headers} <- servers,
          {_header, %{"secret" => name}} <- headers,
          into: MapSet.new() do
        {station, name}
      end

    Enum.sort(for_result)
  end

  def check_secret_references(floor_id, revision_id) do
    references = mcp_secret_references(revision_id)

    set =
      Floors.stored_secret_names(floor_id, references |> Enum.map(&elem(&1, 1)) |> Enum.uniq())

    case Enum.find(references, fn {_station, name} -> not MapSet.member?(set, name) end) do
      nil ->
        :ok

      {station, name} ->
        {:error, {:rule, "Station #{station} requires Floor secret #{name}, which is not set."}}
    end
  end

  def check_extension_references(revision_id) do
    missing =
      from [station, reference, extension] in extension_references(revision_id),
        where: is_nil(extension.identifier),
        order_by: [
          fragment("? COLLATE \"C\"", station.name),
          fragment("? COLLATE \"C\"", reference.identifier)
        ],
        limit: 1,
        select: {station.name, reference.identifier}

    case Repo.one(missing) do
      nil ->
        :ok

      {station, identifier} ->
        {:error,
         {:rule, "Station #{station} requires Extension #{identifier}, which is not registered."}}
    end
  end

  def extension_reference_status(revision_id) do
    Repo.all(
      from [_station, reference, extension] in extension_references(revision_id),
        group_by: [reference.identifier, extension.identifier],
        order_by: fragment("? COLLATE \"C\"", reference.identifier),
        select: %{identifier: reference.identifier, registered: not is_nil(extension.identifier)}
    )
  end

  def revision_stations(revision_id) do
    Repo.all(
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
    )
  end

  def revision_groups(revision_id) do
    Repo.all(
      from group in in_revision(StationGroup, revision_id),
        order_by: [group.position, group.name, group.id],
        select: map(group, [:id, :name, :parent_group_id, :root_station_id])
    )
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

  defp route_destination(peers, _revision_id, {:name, name}) do
    case Repo.one(where(peers, [station], station.name == ^name)) do
      nil ->
        destinations =
          case Repo.all(select(peers, [station], station.name)) do
            [] -> "you have no destinations"
            names -> "your destinations are #{Enum.join(names, ", ")}"
          end

        {:error, {:rule, "supplier must name a Station you send to, and #{destinations}."}}

      station ->
        {:ok, station.id}
    end
  end

  defp route_destination(peers, revision_id, {:id, id}) do
    with {:ok, station} <- fetch(in_revision(Station, revision_id), id) do
      route_destination(peers, revision_id, {:name, station.name})
    end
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
