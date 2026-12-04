defmodule Matara.CrossContext do
  alias Matara.{Floors, Repo, Work}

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

  def list_floor_files(scope, floor_id, page),
    do: Floors.list_files(scope, floor_id, page, Work.attached_files(scope))

  def get_floor_file(scope, floor_id, sha256),
    do: Floors.get_file(scope, floor_id, sha256, Work.attached_files(scope))
end
