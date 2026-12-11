defmodule Matara.Runtime.Projections.ClearedBlockers do
  @moduledoc false

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.Runtime.UseCases
  alias Matara.Work
  alias Matara.Work.Events.BlockerCleared

  def projection do
    %Projection{
      name: "runtime_cleared_blockers",
      partition: Work.partition_name(),
      decode: &Work.decode_event/1,
      handle: &handle/2
    }
  end

  defp handle(multi, %BlockerCleared{} = event),
    do: Multi.run(multi, :unblocked, fn _repo, _changes -> UseCases.Runs.unblock(event) end)

  defp handle(multi, _event), do: multi
end
