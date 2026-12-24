defmodule Matara.Execution.WorkItemWakeups do
  @moduledoc false
  use GenServer

  alias Matara.Execution.Dispatcher
  alias Matara.Execution.TreeConfig
  alias Matara.Work
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed

  @wakeups [
    BlockerCleared,
    WorkItemAmended,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemRejected,
    WorkItemResumed
  ]

  def start_link(%TreeConfig{} = options), do: GenServer.start_link(__MODULE__, options)

  @impl true
  def init(options) do
    :ok = Work.subscribe_work_item_views()
    {:ok, options}
  end

  @impl true
  def handle_info({:work_item_view, work_item_id, change}, options) do
    if change in @wakeups, do: Dispatcher.ensure(options, work_item_id)
    {:noreply, options}
  end
end
