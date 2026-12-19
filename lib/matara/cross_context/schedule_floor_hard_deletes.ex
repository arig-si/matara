defmodule Matara.CrossContext.ScheduleFloorHardDeletes do
  @moduledoc false

  use Oban.Worker, queue: :default, max_attempts: 1

  alias Matara.Access
  alias Matara.CrossContext.HardDeleteFloor
  alias Matara.Floors

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    with {:ok, ids} <- Floors.floors_due_for_hard_delete(Access.system_scope()) do
      Enum.each(ids, &({:ok, _job} = Oban.insert(HardDeleteFloor.new(%{floor_id: &1}))))
    end
  end
end
