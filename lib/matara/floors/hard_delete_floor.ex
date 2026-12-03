defmodule Matara.Floors.HardDeleteFloor do
  @moduledoc false

  use Oban.Worker,
    queue: :default,
    unique: [keys: [:floor_id], period: :infinity, states: :incomplete]

  alias Matara.Accounts.Scope
  alias Matara.Floors

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"floor_id" => id}}) do
    case Floors.hard_delete_floor(Scope.system(), id) do
      {:ok, _id} -> :ok
      {:error, :not_found} -> :ok
      {:error, _reason} = error -> error
    end
  end
end
