defmodule Matara.Revisions.Queries.Stations do
  import Ecto.Query

  alias Matara.Repo
  alias Matara.Revisions.{Queries, Station, StationGroup}
  alias Matara.Work.Input

  def find_station_id_for_handoff(revision_id, parent_station_id, target) do
    with {:ok, parent} <-
           fetch(Queries.Revisions.in_revision(Station, revision_id), parent_station_id),
         {:ok, group} <-
           fetch(Queries.Revisions.in_revision(StationGroup, revision_id), parent.group_id) do
      peers = parent |> destinations(group) |> order_by([station], [station.position, station.id])
      route_destination(peers, revision_id, target)
    end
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
    with {:ok, station} <- fetch(Queries.Revisions.in_revision(Station, revision_id), id) do
      route_destination(peers, revision_id, {:name, station.name})
    end
  end

  defp destinations(station, %{root_station_id: root_id} = group) when station.id == root_id do
    from peer in Queries.Revisions.in_revision(Station, station.revision_id),
      join: target in StationGroup,
      on: target.id == peer.group_id,
      where:
        (peer.group_id == ^group.id and peer.id != ^station.id) or
          (target.parent_group_id == ^group.id and target.root_station_id == peer.id)
  end

  defp destinations(_station, _group), do: from(station in Station, where: false)

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end
end
