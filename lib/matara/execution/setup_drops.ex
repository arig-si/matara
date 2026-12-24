defmodule Matara.Execution.SetupDrops do
  @moduledoc "The count of Extension drops of each Work Item's Setup."

  import Ecto.Query

  alias Matara.Execution.SetupDrop
  alias Matara.Repo

  def add(work_item_id) do
    %SetupDrop{count: count} =
      Repo.insert!(
        %SetupDrop{work_item_id: TypeID.from_string!(to_string(work_item_id)), count: 1},
        on_conflict: [inc: [count: 1]],
        conflict_target: :work_item_id,
        returning: [:count]
      )

    count
  end

  def clear(work_item_id) do
    Repo.delete_all(from drop in SetupDrop, where: drop.work_item_id == ^to_string(work_item_id))
    :ok
  end
end
