defmodule Matara.Floors.ScheduleFloorHardDeletes do
  @moduledoc """
  Run by Oban's Cron plugin: enqueues a `Matara.Floors.HardDeleteFloor` job for each Floor
  due for its hard delete.

  A failed run is not retried; the next scheduled run picks up what is left.
  """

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
