defmodule Matara.Runtime.EventHandlers.ClearedBlockers do
  @moduledoc false

  alias EventSourcing.EventHandler
  alias Matara.Runtime.UseCases
  alias Matara.Work
  alias Matara.Work.Events.BlockerCleared

  def event_handler do
    %EventHandler{
      name: "runtime_cleared_blockers",
      partition: Work.partition_name(),
      decode: &Work.decode_event/1,
      handle: &handle/1
    }
  end

  defp handle(%BlockerCleared{} = event), do: UseCases.Runs.unblock(event)
  defp handle(_event), do: :ok
end
