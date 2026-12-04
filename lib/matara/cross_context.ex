defmodule Matara.CrossContext do
  alias Matara.{Floors, Repo, Revisions, Work}

  def delete_floor(scope, id) do
    result =
      Repo.transact(fn ->
        with {:ok, floor} <- Floors.mark_floor_deleted(scope, id) do
          if Work.floor_has_orders?(floor.id), do: {:error, :conflict}, else: {:ok, floor}
        end
      end)

    if match?({:ok, _}, result), do: Floors.notify_change()
    result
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
end
