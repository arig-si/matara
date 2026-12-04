defmodule Matara.CrossContext do
  alias Matara.{Floors, Repo, Revisions, Work}

  def create_floor(scope, attrs) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.create_floor(scope, attrs),
           {:ok, revision} <- Revisions.create_first_revision(scope, floor),
           {:ok, floor} <- Floors.set_default_revision(scope, floor, revision.id) do
        {:ok, Floors.floor_projection(floor, revision.number)}
      end
    end)
  end

  def rename_floor(scope, id, attrs) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.rename_floor(scope, id, attrs),
           {:ok, revision} <- Revisions.fetch_floor_revision(floor.id, floor.default_revision_id),
           :ok <- check_default_selection(attrs, revision) do
        {:ok, Floors.floor_projection(floor, revision.number)}
      end
    end)
  end

  defp check_default_selection(attrs, revision) do
    if Map.has_key?(attrs, "default_revision_id") or Map.has_key?(attrs, :default_revision_id) do
      with {:ok, _station_id} <- Revisions.find_top_root_station_id(revision.id), do: :ok
    else
      :ok
    end
  end

  def delete_floor(scope, id) do
    transact_change(fn ->
      with {:ok, floor} <- Floors.mark_floor_deleted(scope, id) do
        if Work.floor_has_orders?(floor.id), do: {:error, :conflict}, else: {:ok, floor}
      end
    end)
  end

  def hard_delete_floor(scope, id) do
    with {:ok, _floor} <- Floors.fetch_deleted_floor(scope, id),
         :ok <- Revisions.delete_floor_skills(scope, id) do
      Floors.hard_delete_floor(scope, id)
    end
  end

  def list_floor_files(scope, floor_id, page),
    do: Floors.list_files(scope, floor_id, page, Work.attached_files(scope))

  def get_floor_file(scope, floor_id, sha256),
    do: Floors.get_file(scope, floor_id, sha256, Work.attached_files(scope))

  defp transact_change(fun) do
    result = Repo.transact(fun)
    if match?({:ok, _}, result), do: Floors.notify_change()
    result
  end
end
