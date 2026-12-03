defmodule Matara.Floors.HardDeleteFloors do
  @moduledoc """
  Removes deleted Floors once they are old enough, run by Oban's Cron plugin.

  A failed run is not retried; the next scheduled run picks up what is left.
  """

  use Oban.Worker, queue: :default, max_attempts: 1

  alias Matara.Accounts.Scope
  alias Matara.Floors

  @impl Oban.Worker
  def perform(%Oban.Job{}) do
    with {:ok, _ids} <- Floors.hard_delete_floors(Scope.system()), do: :ok
  end
end
