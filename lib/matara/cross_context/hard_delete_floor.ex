defmodule Matara.CrossContext.HardDeleteFloor do
  @moduledoc false

  use Oban.Worker,
    queue: :default,
    unique: [keys: [:floor_id], period: :infinity, states: :incomplete]

  alias Matara.Access
  alias Matara.CrossContext

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"floor_id" => id}}) do
    case CrossContext.hard_delete_floor(Access.system_scope(), id) do
      {:ok, _id} -> :ok
      {:error, :not_found} -> :ok
      {:error, _reason} = error -> error
    end
  end
end
