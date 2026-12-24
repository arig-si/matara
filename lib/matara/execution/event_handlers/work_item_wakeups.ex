defmodule Matara.Execution.EventHandlers.WorkItemWakeups do
  @moduledoc false

  alias EventSourcing.EventHandler
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.TreeConfig
  alias Matara.Work
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed

  def event_handler(options \\ TreeConfig.default()) do
    %EventHandler{
      name: "execution_work_item_wakeups",
      partition: Work.partition_name(),
      decode: &{&1.stream_version, Work.decode_event(&1)},
      handle: &handle(&1, options)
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

  defp handle({version, %type{} = event}, options) when type in @wakeups do
    with :ok <- Work.await_work_items(event.work_order_id, version),
         :ok <- Work.await_blockers(event.work_order_id, version) do
      Dispatcher.ensure(options, event.work_item_id)
    end
  end

  defp handle(_event, _options), do: :ok
end
