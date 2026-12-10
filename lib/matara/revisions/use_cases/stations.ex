defmodule Matara.Revisions.UseCases.Stations do
  @moduledoc """
  Station writes run with `log: false, telemetry_event: nil`, because a Station can carry an
  authored setup script.
  """

  import Ecto.Changeset
  import Ecto.Query
  import Matara.Repo, only: [fetch: 2]
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2, visible_revisions: 1]

  alias Matara.Access.Scope
  alias Matara.Configuration
  alias Matara.Extensions.Extension
  alias Matara.Floors
  alias Matara.Input
  alias Matara.Page
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.MCPServers
  alias Matara.Revisions.Queries
  alias Matara.Revisions.Revision
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup
  alias Matara.Revisions.UseCases

  @write_options [log: false, telemetry_event: nil]

  def list_stations(scope, revision_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_stations, scope),
         {:ok, revision} <- fetch(visible_revisions(scope), revision_id) do
      Station
      |> in_revision(revision.id)
      |> Page.paginate_siblings(:group_id, page, &Function.identity/1)
      |> Page.map_page(&loaded_station(&1, scope))
    end
  end

  def list_extension_references(scope, revision_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_extension_references, scope),
         {:ok, revision} <- fetch(visible_revisions(scope), revision_id) do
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
        &Function.identity/1,
        Extension.identifier_regex()
      )
    end
  end

  def list_secret_references(scope, revision_id, page) do
    with :ok <- Bodyguard.permit(Revisions, :list_secret_references, scope),
         {:ok, revision} <- fetch(visible_revisions(scope), revision_id),
         {:ok, page} <-
           Page.paginate_list(
             secret_reference_names(revision.id),
             page,
             Configuration.key_pattern()
           ) do
      set = Floors.stored_secret_names(revision.floor_id, page.data)
      {:ok, %{page | data: Enum.map(page.data, &%{name: &1, set: MapSet.member?(set, &1)})}}
    end
  end

  def get_station!(scope, id) do
    stations = visible_stations(scope)

    visible =
      if Bodyguard.permit?(Revisions, :get_station, scope),
        do: stations,
        else: where(stations, false)

    Repo.get_uuid!(visible, id)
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

  def runner_station(scope, id) do
    with :ok <- Bodyguard.permit(Revisions, :runner_station, scope),
         do: fetch_runner_station(scope, id)
  end

  def agent_configuration(scope, station_id, profile_name) do
    with :ok <- Bodyguard.permit(Revisions, :agent_configuration, scope),
         {:ok, station, revision} <- fetch_runner_station(scope, station_id),
         {:ok, group} <- fetch(in_revision(StationGroup, revision.id), station.group_id),
         {:ok, profile} <- Queries.Profiles.selected_profile(station.profiles, profile_name) do
      peers = Queries.Stations.handoff_destinations(station, group)

      {:ok,
       %{
         floor_id: revision.floor_id,
         handoff_rounds: revision.handoff_rounds,
         station: assigned_station(station, profile),
         profile: profile,
         stations: Enum.map(Repo.all(peers), &station_projection(&1, scope))
       }}
    end
  end

  def mcp_server_for_runner(scope, item_id, name) do
    with :ok <- Bodyguard.permit(Revisions, :resolve_mcp_server, scope),
         %Scope{subject_id: ^item_id} <- scope,
         {:ok, station, %Revision{frozen: true} = revision} <-
           fetch_runner_station(scope, scope.station_id),
         %{"url" => url, "headers" => headers} <-
           Enum.find(station.mcp_servers, &(&1["name"] == name)) do
      {:ok, %{floor_id: revision.floor_id, url: url, headers: headers}}
    else
      {:error, _} = error -> error
      _ -> {:error, :not_found}
    end
  end

  defp secret_reference_names(revision_id) do
    revision_id
    |> Queries.Stations.mcp_secret_references()
    |> Enum.map(&elem(&1, 1))
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp fetch_runner_station(scope, id) do
    with %Scope{station_id: ^id} <- scope,
         {:ok, station} <- fetch(Station, id),
         {:ok, revision} <- fetch(visible_revisions(scope), station.revision_id) do
      {:ok, station, revision}
    else
      %Scope{} -> {:error, :not_found}
      {:error, _} = error -> error
    end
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

  defp visible_stations(scope) do
    revisions = from rev in visible_revisions(scope), select: rev.id
    from station in Station, where: station.revision_id in subquery(revisions)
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
          Queries.Revisions.all_groups_rooted?(revision.id) ->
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

  defp loaded_station(station, %Scope{kind: :runner, station_id: station_id} = scope)
       when station.id != station_id, do: {:ok, station_projection(station, scope)}

  defp loaded_station(station, scope) do
    with :ok <- Queries.Profiles.validate_profiles(station.profiles),
         do: {:ok, station_projection(station, scope)}
  end

  defp station_projection(station, %Scope{kind: :runner, station_id: station_id})
       when station.id != station_id do
    station
    |> station_topology()
    |> Map.delete(:prompt)
    |> Map.update!(:profiles, fn profiles ->
      Enum.map(profiles, &Map.delete(&1, :harness_settings))
    end)
  end

  defp station_projection(station, %Scope{kind: :runner}), do: station_topology(station)
  defp station_projection(station, _scope), do: station_projection(station)

  defp station_projection(station) do
    station
    |> station_topology()
    |> Map.merge(Map.take(station, [:mcp_servers, :extensions, :setup]))
  end

  defp station_topology(station) do
    station
    |> Map.take([:id, :revision_id, :group_id, :name, :title, :job, :prompt, :position, :skills])
    |> Map.put(:profiles, Enum.map(station.profiles, &profile_projection/1))
  end

  defp profile_projection(profile) do
    profile
    |> Map.from_struct()
    |> Map.delete(:id)
  end
end
