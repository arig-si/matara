defmodule Matara.Revisions.UseCases.Fork do
  @moduledoc """
  The copied Stations are written with `log: false, telemetry_event: nil`, because a Station can
  carry an authored setup script.
  """

  import Ecto.Query
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2]

  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Queries
  alias Matara.Revisions.Revision
  alias Matara.Revisions.Station
  alias Matara.Revisions.StationGroup
  alias Matara.Revisions.UseCases

  @station_write_options [log: false, telemetry_event: nil]

  def fork_revision(scope, id) do
    with {:ok, source} <- Repo.fetch(Queries.Revisions.visible_revisions(scope), id),
         :ok <- Bodyguard.permit(Revisions, :fork_revision, scope, source) do
      copy(source.id)
    end
  end

  defp copy(id) do
    UseCases.Revisions.with_locked_revision(id, fn source ->
      config = Map.take(source, [:floor_id, :runtime, :handoff_rounds, :load_on_start])
      revisions = from rev in Revision, where: rev.floor_id == ^source.floor_id
      next_number = Repo.aggregate(revisions, :max, :number) + 1
      fork = struct(Revision, Map.put(config, :number, next_number))

      with :ok <- Queries.Profiles.validate_revision_profiles(source.id),
           {:ok, fork} <- Repo.insert(fork),
           :ok <- UseCases.Skills.copy_skills(source.id, fork.id) do
        clone_topology(source.id, fork.id)
        {:ok, revision_projection(fork)}
      end
    end)
  end

  defp clone_topology(source_id, fork_id) do
    groups = Repo.all(from group in in_revision(StationGroup, source_id), order_by: group.id)
    by_parent = Enum.group_by(groups, & &1.parent_group_id)
    group_ids = clone_groups(by_parent, nil, nil, fork_id, %{})

    stations = Repo.all(from station in in_revision(Station, source_id), order_by: station.id)

    station_ids =
      Map.new(stations, fn station ->
        fields =
          Map.take(station, [
            :name,
            :title,
            :job,
            :prompt,
            :position,
            :skills,
            :mcp_servers,
            :extensions,
            :setup
          ])

        clone =
          Station
          |> struct(
            Map.merge(fields, %{
              revision_id: fork_id,
              group_id: Map.fetch!(group_ids, station.group_id),
              profiles: Enum.map(station.profiles, &%{&1 | id: nil})
            })
          )
          |> Repo.insert!(@station_write_options)

        {station.id, clone.id}
      end)

    for group <- groups, not is_nil(group.root_station_id) do
      Repo.update_all(
        from(clone in StationGroup, where: clone.id == ^Map.fetch!(group_ids, group.id)),
        set: [root_station_id: Map.fetch!(station_ids, group.root_station_id)]
      )
    end
  end

  defp clone_groups(by_parent, source_parent_id, fork_parent_id, fork_id, ids) do
    Enum.reduce(Map.get(by_parent, source_parent_id, []), ids, fn group, ids ->
      clone =
        Repo.insert!(%StationGroup{
          revision_id: fork_id,
          name: group.name,
          position: group.position,
          parent_group_id: fork_parent_id
        })

      clone_groups(by_parent, group.id, clone.id, fork_id, Map.put(ids, group.id, clone.id))
    end)
  end

  defp revision_projection(revision),
    do:
      Map.take(revision, [
        :id,
        :floor_id,
        :number,
        :frozen,
        :runtime,
        :handoff_rounds,
        :load_on_start
      ])
end
