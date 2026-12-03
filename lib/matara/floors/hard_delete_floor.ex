defmodule Matara.Floors.HardDeleteFloor do
  @moduledoc """
  Hard-deletes one deleted Floor. A Floor has at most one such job waiting or running.
  """

  use Oban.Worker,
    queue: :default,
    unique: [keys: [:floor_id], period: :infinity, states: :incomplete]

  alias Matara.Accounts.Scope
  alias Matara.Floors

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"floor_id" => id}}) do
    case Floors.hard_delete_floor(Scope.system(), id) do
      {:ok, _id} -> :ok
      # Already removed by an earlier job.
      {:error, :not_found} -> :ok
      {:error, _reason} = error -> error
    end
  end
end
