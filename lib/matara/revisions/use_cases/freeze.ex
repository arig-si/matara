defmodule Matara.Revisions.UseCases.Freeze do
  @moduledoc false
  import Ecto.Changeset, only: [change: 2]
  import Ecto.Query

  alias Matara.Floors
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Queries
  alias Matara.Revisions.Revision

  def freeze_for_order(scope, floor_id, revision_id) do
    if Repo.in_transaction?(), do: freeze(scope, floor_id, revision_id), else: {:error, :conflict}
  end

  defp freeze(scope, floor_id, revision_id) do
    with true <- Queries.Revisions.floor_visible?(scope, floor_id) || {:error, :not_found},
         :ok <- Bodyguard.permit(Revisions, :freeze_for_order, scope),
         {:ok, floor} <- Floors.lock_floor(floor_id, :update),
         {:ok, revision} <-
           Repo.fetch(
             lock(revisions_of(floor.id), "FOR UPDATE"),
             revision_id || floor.default_revision_id
           ),
         {:ok, station_id} <- Queries.Stations.find_top_root_station_id(revision.id),
         :ok <- Queries.Profiles.validate_revision_profiles(revision.id),
         {:ok, _frozen} <- persist_freeze(revision) do
      {:ok, %{floor_id: floor.id, revision_id: revision.id, station_id: station_id}}
    end
  end

  defp persist_freeze(%Revision{frozen: true} = revision), do: {:ok, revision}

  defp persist_freeze(revision) do
    revision |> change(frozen: true) |> Repo.update()
  end

  defp revisions_of(floor_id), do: from(rev in Revision, where: rev.floor_id == ^floor_id)
end
