defmodule Matara.Floors.ScheduleFloorHardDeletes do
  @moduledoc false

  use Oban.Worker, queue: :default, max_attempts: 1

  alias Matara.Accounts.Scope
  alias Matara.Floors
  alias Matara.Floors.HardDeleteFloor

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    with {:ok, ids} <- Floors.floors_due_for_hard_delete(Scope.system()) do
      Enum.each(ids, &({:ok, _job} = Oban.insert(HardDeleteFloor.new(%{floor_id: &1}))))
    end
  end
end
