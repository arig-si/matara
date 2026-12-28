defmodule Matara.Execution.WorkItemWakeups do
  @moduledoc "Asks the Dispatcher to look at a Work Item without a running Workbench server when what Work shows about it changed."
  use GenServer

  alias Matara.Execution.Dispatcher
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.WorkbenchServer
  alias Matara.Work

  def start_link(%TreeConfig{} = options), do: GenServer.start_link(__MODULE__, options)

  @impl true
  def init(options) do
    Work.subscribe_work_item_views()
    Work.subscribe_work_item_blockers()
    {:ok, options}
  end

  @impl true
  def handle_info({message, work_item_id}, options)
      when message in [:work_item_view, :work_item_blockers] do
    if is_nil(WorkbenchServer.whereis(options, work_item_id)),
      do: Dispatcher.ensure(options, work_item_id)

    {:noreply, options}
  end
end
