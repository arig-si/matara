defmodule Matara.Workers.DeleteFloor do
  @moduledoc """
  Deletes a Floor in the background. `Matara.Floors.delete_floor/2` queues it.

  This is the shape to copy for a new job:

    * The worker is thin. The work is a context function that the job calls
      with the ids from its arguments.
    * Arguments are JSON, so their keys arrive as strings.
    * The work is safe to repeat. Oban runs a job again when it returns an
      error, raises, or the node stops while it runs.
    * `perform/1` returns `:ok` when the work is done, `{:error, reason}` to
      try again later, and `{:cancel, reason}` when trying again cannot help.
    * A job that follows from a database change is inserted in the same
      transaction as that change, as `Matara.Floors.delete_floor_now/1` does.
  """

  use Oban.Worker, queue: :default, max_attempts: 10

  alias Matara.Floors

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"floor_id" => floor_id}}) do
    case Floors.delete_floor_now(floor_id) do
      {:ok, _outcome} -> :ok
      # A Work Order was submitted after the deletion was queued.
      {:error, :conflict} -> {:cancel, "the Floor has Work Orders"}
      {:error, _reason} = error -> error
    end
  end
end
