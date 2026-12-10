defmodule Matara.Revisions.UseCases.Contents do
  @moduledoc "Reads of what a Revision holds, for a user looking at it."

  import Ecto.Query
  import Matara.Revisions.Queries.Revisions, only: [in_revision: 2]

  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Queries
  alias Matara.Revisions.Skill

  def list_floor_revisions(scope, floor_id, selected_number, limit) do
    with :ok <- Bodyguard.permit(Revisions, :list_floor_revisions, scope),
         :ok <- visible_floor(scope, floor_id) do
      {:ok, Queries.Revisions.floor_revision_tabs(scope, floor_id, selected_number, limit)}
    end
  end

  def read_revision_contents(scope, floor_id, number) do
    with :ok <- Bodyguard.permit(Revisions, :read_revision_contents, scope),
         :ok <- visible_floor(scope, floor_id),
         {:ok, revision} <-
           Queries.Revisions.fetch_floor_revision_by_number(scope, floor_id, number) do
      {:ok,
       %{
         revision:
           Map.take(revision, [:id, :number, :frozen, :runtime, :handoff_rounds, :load_on_start]),
         groups: Queries.Stations.revision_groups(revision.id),
         stations:
           revision.id |> Queries.Stations.revision_stations() |> Enum.map(&station_view/1),
         skills: skill_names(revision.id),
         secret_references: secret_references(revision),
         extension_references: Queries.Stations.extension_reference_status(revision.id)
       }}
    end
  end

  defp station_view(station) do
    profiles =
      for profile <- station.profiles,
          do: Map.take(profile, [:name, :harness, :model, :recommended])

    %{station | profiles: profiles}
  end

  defp skill_names(revision_id) do
    Repo.all(
      from skill in in_revision(Skill, revision_id),
        order_by: skill.name,
        select: skill.name
    )
  end

  defp secret_references(revision) do
    users =
      for {station, name} <- Queries.Stations.mcp_secret_references(revision.id),
          reduce: %{} do
        acc -> Map.update(acc, name, [station], &(&1 ++ [station]))
      end

    set = Floors.stored_secret_names(revision.floor_id, Map.keys(users))

    for {name, stations} <- Enum.sort(users) do
      %{name: name, set: MapSet.member?(set, name), stations: stations}
    end
  end

  defp visible_floor(scope, floor_id) do
    if Queries.Revisions.floor_visible?(scope, floor_id), do: :ok, else: {:error, :not_found}
  end
end
