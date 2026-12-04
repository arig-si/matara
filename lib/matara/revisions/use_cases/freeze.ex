defmodule Matara.Revisions.UseCases.Freeze do
  import Ecto.Query
  import Ecto.Changeset, only: [change: 2]
  import Matara.Accounts, only: [refresh_scope: 1]

  alias Matara.{Floors, Repo}
  alias Matara.Access.Scope
  alias Matara.Revisions.{Queries, Revision}
  alias Matara.Work.Input

  def freeze_for_order(scope, floor_id, revision_id) do
    if Repo.in_transaction?(), do: freeze(scope, floor_id, revision_id), else: {:error, :conflict}
  end

  defp freeze(scope, floor_id, revision_id) do
    with {:ok, scope} <- refresh_scope(scope),
         {:ok, _floor} <- Floors.fetch_visible_floor(scope, floor_id),
         :ok <- authorize(scope, :freeze_for_order),
         {:ok, floor} <- Floors.lock_floor(floor_id, :update),
         {:ok, revision} <-
           fetch(
             lock(revisions_of(floor.id), "FOR UPDATE"),
             revision_id || floor.default_revision_id
           ),
         {:ok, scope} <- refresh_scope(scope),
         :ok <- authorize(scope, :freeze_for_order),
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

  defp authorize(%Scope{kind: :system}, :freeze_for_order), do: :ok

  defp authorize(%Scope{kind: :person} = scope, :freeze_for_order) do
    if Scope.member?(scope), do: :ok, else: {:error, :forbidden}
  end

  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp fetch(query, id) do
    with {:ok, id} <- Input.parse_id(id),
         record when not is_nil(record) <- Repo.get(query, id) do
      {:ok, record}
    else
      _ -> {:error, :not_found}
    end
  end
end
