defmodule Matara.Execution.EventHandlers.WorkItemWakeups do
  @moduledoc false

  alias EventSourcing.EventHandler
  alias Matara.Execution.Dispatcher
  alias Matara.Work
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed

  def event_handler do
    %EventHandler{
      name: "execution_work_item_wakeups",
      partition: Work.partition_name(),
      decode: &Work.decode_event/1,
      handle: &handle/1
    }
  end

  @wakeups [
    BlockerCleared,
    WorkItemAmended,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemRejected,
    WorkItemResumed
  ]

  defp handle(%type{work_item_id: work_item_id}) when type in @wakeups do
    Dispatcher.ensure(work_item_id)
    :ok
  end

  defp handle(_event), do: :ok
end
