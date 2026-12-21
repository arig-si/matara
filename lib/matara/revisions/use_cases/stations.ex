defmodule Matara.Revisions.UseCases.Stations do
  @moduledoc """
  Station writes run with `log: false, telemetry_event: nil`, because a Station can carry an
  authored setup script.
  """

  import Ecto.Changeset
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2]

  alias Matara.Access.Scope
  alias Matara.Configuration
  alias Matara.Extensions.Extension
  alias Matara.Floors
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.ExtensionReferenceStatus
  alias Matara.Revisions.MCPServers
  alias Matara.Revisions.Queries
  alias Matara.Revisions.Revision
  alias Matara.Revisions.SecretReferenceStatus
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup
  alias Matara.Revisions.UseCases

  @write_options [log: false, telemetry_event: nil]

  def station_names(station_ids),
    do: station_ids |> Queries.Stations.station_names() |> Repo.all() |> Map.new()

  def launch_details(station_ids),
    do: station_ids |> Queries.Stations.launch_details() |> Repo.all() |> Map.new()

  def station_counts(revision_ids),
    do: revision_ids |> Queries.Stations.station_counts() |> Repo.all() |> Map.new()

  def find_station_id_for_handoff(revision_id, parent_station_id, target) do
    with {:ok, parent} <- fetch(in_revision(Station, revision_id), parent_station_id),
         {:ok, group} <- fetch(in_revision(StationGroup, revision_id), parent.group_id) do
      parent
      |> Queries.Stations.handoff_destinations(group)
      |> route_destination(revision_id, target)
    end
  end

  def find_top_root_station_id(revision_id) do
    with true <- UseCases.Revisions.all_groups_rooted?(revision_id),
         station_id when not is_nil(station_id) <-
           Repo.one(Queries.Stations.top_root_station_id(revision_id)) do
      {:ok, station_id}
    else
      _incomplete -> {:error, :conflict}
    end
  end

  def mcp_secret_references(revision_id) do
    references =
      for {station, servers} <- Repo.all(Queries.Stations.station_mcp_servers(revision_id)),
          %{"headers" => headers} <- servers,
          {_header, %{"secret" => name}} <- headers,
          into: MapSet.new() do
        {station, name}
      end

    Enum.sort(references)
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
    case Repo.one(Queries.Stations.first_missing_extension_reference(revision_id)) do
      nil ->
        :ok

      {station, identifier} ->
        {:error,
         {:rule, "Station #{station} requires Extension #{identifier}, which is not registered."}}
    end
  end

  def list_stations(scope, revision_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_stations, scope),
         {:ok, revision} <- fetch(Revision, revision_id) do
      Station
      |> in_revision(revision.id)
      |> Page.paginate_siblings(:group_id, page, &Function.identity/1)
      |> Page.map_page(&loaded_station/1)
    end
  end

  def list_extension_references(scope, revision_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_extension_references, scope),
         {:ok, revision} <- fetch(Revision, revision_id) do
      references = Queries.Stations.extension_references(revision.id)

      identifiers =
        from [_station, reference, extension] in references,
          select: %{
            identifier: fragment("? COLLATE \"C\"", reference.identifier),
            registered: not is_nil(extension.identifier)
          },
          distinct: true

      Page.paginate(
        from(reference in subquery(identifiers)),
        :identifier,
        page,
        &struct(ExtensionReferenceStatus, &1),
        Extension.identifier_regex()
      )
    end
  end

  def list_secret_references(scope, revision_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_secret_references, scope),
         {:ok, revision} <- fetch(Revision, revision_id),
         {:ok, page} <-
           Page.paginate_list(
             secret_reference_names(revision.id),
             page,
             Configuration.key_pattern()
           ) do
      set = Floors.stored_secret_names(revision.floor_id, page.data)

      {:ok,
       %{
         page
         | data:
             Enum.map(page.data, &%SecretReferenceStatus{name: &1, set: MapSet.member?(set, &1)})
       }}
    end
  end

  def get_station!(scope, id) do
    Bodyguard.permit!(Revisions, :get_station, scope)
    Repo.get!(Station, id)
  end

  def create_station(scope, attrs) do
    with :ok <- Bodyguard.permit(Revisions, :create_station, scope) do
      revision_id = Map.get(attrs, "revision_id", attrs[:revision_id])

      record = %Station{revision_id: revision_id}

      with {:ok, _revision} <- UseCases.Revisions.mutable_revision(record) do
        UseCases.Revisions.mutate_revision(record, fn revision ->
          save_station(
            %Station{revision_id: revision.id},
            attrs,
            &Repo.insert(&1, @write_options)
          )
        end)
      end
    end
  end

  def update_station(scope, %Station{} = station, attrs) do
    with :ok <- Bodyguard.permit(Revisions, :update_station, scope, station) do
      UseCases.Revisions.mutate_revision(station, fn _revision ->
        save_station(station, attrs, &Repo.update(&1, @write_options))
      end)
    end
  end

  def delete_station(scope, %Station{} = station) do
    with :ok <- Bodyguard.permit(Revisions, :delete_station, scope, station) do
      UseCases.Revisions.mutate_revision(station, fn revision ->
        with :ok <- Queries.Profiles.validate_profiles(station.profiles),
             :ok <- remove_root(station, revision) do
          Repo.delete(station, @write_options)
        end
      end)
    end
  end

  def fetch_runtime_station(%Scope{}, id) do
    with {:ok, station} <- fetch(Station, id), do: {:ok, Station.with_mcp_server_names(station)}
  end

  def fetch_runner_station(%Scope{}, station_id, profile_name) do
    with {:ok, station} <- fetch(Station, station_id),
         {:ok, _profile} <- Queries.Profiles.selected_profile(station.profiles, profile_name),
         do: {:ok, Station.with_mcp_server_names(station)}
  end

  def list_handoff_destinations(%Scope{}, station_id) do
    with {:ok, station, revision} <- fetch_station(station_id),
         {:ok, group} <- fetch(in_revision(StationGroup, revision.id), station.group_id) do
      peers = station |> Queries.Stations.handoff_destinations(group) |> Repo.all()
      {:ok, Enum.map(peers, &peer_projection/1)}
    end
  end

  def agent_configuration(%Scope{}, station_id, profile_name) do
    with {:ok, station, revision} <- fetch_station(station_id),
         {:ok, group} <- fetch(in_revision(StationGroup, revision.id), station.group_id),
         {:ok, profile} <- Queries.Profiles.selected_profile(station.profiles, profile_name) do
      peers = Queries.Stations.handoff_destinations(station, group)

      {:ok,
       %{
         floor_id: revision.floor_id,
         handoff_rounds: revision.handoff_rounds,
         station: assigned_station(station, profile),
         profile: profile,
         stations: Enum.map(Repo.all(peers), &peer_projection/1)
       }}
    end
  end

  def station_mcp_server(%Scope{}, station_id, name) do
    with {:ok, station, %Revision{frozen: true} = revision} <- fetch_station(station_id),
         %{"url" => url, "headers" => headers} <-
           Enum.find(station.mcp_servers, &(&1["name"] == name)) do
      {:ok, %{floor_id: revision.floor_id, url: url, headers: headers}}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  def fetch_station(id) do
    with {:ok, station} <- fetch(Station, id),
         {:ok, revision} <- fetch(Revision, station.revision_id),
         do: {:ok, station, revision}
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

  defp secret_reference_names(revision_id) do
    revision_id
    |> mcp_secret_references()
    |> Enum.map(&elem(&1, 1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp assigned_station(station, profile) do
    servers =
      if profile && MCPServers.supported_harness?(profile.harness) do
        Enum.map(station.mcp_servers, &%{name: &1["name"]})
      else
        []
      end

    station
    |> Map.take([:id, :name, :title, :job, :prompt])
    |> Map.put(:mcp_servers, servers)
  end

  defp remove_root(station, revision) do
    group = Repo.get!(StationGroup, station.group_id)
    floor = Floors.get_floor!(Scope.system(), revision.floor_id)

    cond do
      group.root_station_id != station.id ->
        :ok

      Repo.exists?(
        from row in Station, where: row.group_id == ^group.id and row.id != ^station.id
      ) ->
        Input.refuse(
          station,
          :rooted_group,
          "has other Stations"
        )

      floor.default_revision_id == revision.id and
          UseCases.Revisions.all_groups_rooted?(revision.id) ->
        Input.refuse(station, :default_revision, "needs this Root Station")

      true ->
        with {:ok, _group} <- group |> change(root_station_id: nil) |> Repo.update(), do: :ok
    end
  end

  defp save_station(station, attrs, save) do
    changeset = Station.changeset(station, attrs)

    with {:ok, %{group_id: group_id}} <- apply_action(changeset, :validate),
         {:ok, group} <- station_group(changeset, group_id),
         :ok <- check_station_move(changeset, group_id),
         :ok <- validate_station_skills(changeset),
         {:ok, saved} <- save.(changeset),
         :ok <- set_first_root(group, saved.id) do
      {:ok, saved}
    end
  end

  defp set_first_root(%StationGroup{root_station_id: nil} = group, station_id) do
    with {:ok, _group} <- group |> change(root_station_id: station_id) |> Repo.update(), do: :ok
  end

  defp set_first_root(_group, _station_id), do: :ok

  defp station_group(%{data: station} = changeset, group_id) do
    case fetch(in_revision(StationGroup, station.revision_id), group_id) do
      {:ok, group} ->
        {:ok, group}

      {:error, :not_found} ->
        Input.refuse(changeset, :group_id, "does not exist")
    end
  end

  defp check_station_move(%{data: %Station{group_id: group_id}}, group_id), do: :ok
  defp check_station_move(%{data: %Station{id: nil}}, _group_id), do: :ok

  defp check_station_move(%{data: station} = changeset, _group_id) do
    group = Repo.get!(StationGroup, station.group_id)

    if group.root_station_id == station.id,
      do:
        Input.refuse(
          changeset,
          :group_id,
          "cannot change for a Root Station"
        ),
      else: :ok
  end

  defp validate_station_skills(changeset) do
    names = get_change(changeset, :skills, [])

    case UseCases.Skills.validate_skill_names(changeset.data.revision_id, names) do
      :ok ->
        :ok

      {:error, name} ->
        changeset
        |> add_error(:skills, "contains an unknown Skill", name: name)
        |> apply_action(:validate)
    end
  end

  defp loaded_station(station) do
    with :ok <- Queries.Profiles.validate_profiles(station.profiles),
         do: {:ok, station_projection(station)}
  end

  defp station_projection(station) do
    station
    |> station_topology()
    |> Map.merge(Map.take(station, [:mcp_servers, :extensions, :setup]))
  end

  defp peer_projection(station) do
    station
    |> station_topology()
    |> Map.delete(:prompt)
    |> Map.update!(:profiles, fn profiles ->
      Enum.map(profiles, &Map.delete(&1, :harness_settings))
    end)
  end

  defp station_topology(station) do
    station
    |> Map.take([
      :id,
      :revision_id,
      :group_id,
      :name,
      :title,
      :job,
      :prompt,
      :position,
      :skills,
      :worker
    ])
    |> Map.put(:profiles, Enum.map(station.profiles, &profile_projection/1))
  end

  defp profile_projection(profile) do
    profile
    |> Map.from_struct()
    |> Map.delete(:id)
  end
end
