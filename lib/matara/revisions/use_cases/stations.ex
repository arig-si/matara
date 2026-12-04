defmodule Matara.Revisions.UseCases.Stations do
  @moduledoc """
  Station writes run with `log: false, telemetry_event: nil`, because a Station can carry an
  authored setup script.
  """

  import Ecto.Changeset
  import Ecto.Query
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2, visible_revisions: 1]

  alias Matara.{Accounts, Floors, Repo}
  alias Matara.Access.Scope
  alias Matara.Revisions.{Queries, Station, StationGroup, UseCases}
  alias Matara.Work.{Input, Page}

  @write_options [log: false, telemetry_event: nil]

  def list_stations(scope, revision_id, page) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         :ok <- authorize(scope, :list_stations),
         {:ok, revision} <- fetch(visible_revisions(scope), revision_id) do
      Station
      |> in_revision(revision.id)
      |> Page.list_siblings(:group_id, page, &Function.identity/1)
      |> Page.map(&loaded_station(&1, scope))
    end
  end

  def create_station(scope, revision_id, attrs) do
    UseCases.Revisions.mutate_revision(scope, revision_id, fn revision ->
      save_station(%Station{revision_id: revision.id}, attrs, &Repo.insert(&1, @write_options))
    end)
  end

  def update_station(scope, id, attrs) do
    mutate_station(scope, id, Station, fn station, _revision ->
      save_station(station, attrs, &Repo.update(&1, @write_options))
    end)
  end

  def delete_station(scope, id) do
    mutate_station(scope, id, lock(Station, "FOR UPDATE"), fn station, revision ->
      with :ok <- Queries.Profiles.validate_profiles(station.profiles),
           :ok <- remove_root(station, revision),
           {:ok, deleted} <- Repo.delete(station) do
        {:ok, station_projection(deleted)}
      end
    end)
  end

  defp mutate_station(scope, id, query, fun) do
    with {:ok, scope} <- Accounts.refresh_scope(scope),
         {:ok, station} <- fetch(visible_stations(scope), id) do
      UseCases.Revisions.mutate_revision(scope, station.revision_id, fn revision ->
        with {:ok, current_station} <- fetch(in_revision(query, revision.id), id),
             do: fun.(current_station, revision)
      end)
    end
  end

  defp visible_stations(scope) do
    revisions = from rev in visible_revisions(scope), select: rev.id
    from station in Station, where: station.revision_id in subquery(revisions)
  end

  defp remove_root(station, revision) do
    group = Repo.get!(StationGroup, station.group_id)
    {:ok, floor} = Floors.fetch_floor(revision.floor_id)

    cond do
      group.root_station_id != station.id ->
        :ok

      Repo.exists?(
        from row in Station, where: row.group_id == ^group.id and row.id != ^station.id
      ) ->
        {:error, :conflict}

      floor.default_revision_id == revision.id and
          Queries.Revisions.all_groups_rooted?(revision.id) ->
        {:error, :conflict}

      true ->
        with {:ok, _group} <- group |> change(root_station_id: nil) |> Repo.update(), do: :ok
    end
  end

  defp save_station(station, attrs, save) do
    changeset = Station.changeset(station, attrs)

    with {:ok, %{group_id: group_id}} <- apply_action(changeset, :validate),
         {:ok, group} <- fetch(in_revision(StationGroup, station.revision_id), group_id),
         :ok <- check_station_move(station, group_id),
         :ok <- validate_station_skills(changeset),
         {:ok, saved} <- save.(changeset),
         :ok <- set_first_root(group, saved.id) do
      {:ok, station_projection(saved)}
    end
  end

  defp set_first_root(%StationGroup{root_station_id: nil} = group, station_id) do
    with {:ok, _group} <- group |> change(root_station_id: station_id) |> Repo.update(), do: :ok
  end

  defp set_first_root(_group, _station_id), do: :ok

  defp check_station_move(%Station{group_id: group_id}, group_id), do: :ok
  defp check_station_move(%Station{id: nil}, _group_id), do: :ok

  defp check_station_move(station, _group_id) do
    group = Repo.get!(StationGroup, station.group_id)
    if group.root_station_id == station.id, do: {:error, :conflict}, else: :ok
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

  defp authorize(%Scope{kind: :system}, _action), do: :ok
  defp authorize(%Scope{kind: :person}, :list_stations), do: :ok
  defp authorize(%Scope{kind: :runner}, :list_stations), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end

  defp loaded_station(station, %Scope{kind: :runner, station_id: station_id} = scope)
       when station.id != station_id,
       do: {:ok, station_projection(station, scope)}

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
