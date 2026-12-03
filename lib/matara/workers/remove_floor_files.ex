defmodule Matara.Workers.RemoveFloorFiles do
  @moduledoc """
  Removes a deleted Floor's Files from storage. `Matara.Floors.delete_floor_now/1`
  queues it together with the delete.

  The Floor's File rows are gone by the time this runs, so the job carries the
  digests the storage backend needs. A storage failure is tried again.
  """

  use Oban.Worker, queue: :default, max_attempts: 20

  alias Matara.Files

  @impl Oban.Worker
  def perform(%Oban.Job{args: %{"floor_id" => floor_id, "digests" => digests}}) do
    Files.remove_floor_files(floor_id, digests)
  end
end
