defmodule Matara.Execution.WorkItemWakeups do
  @moduledoc false
  use GenServer

  alias Matara.Execution.Dispatcher
  alias Matara.Execution.TreeConfig
  alias Matara.Work

  def start_link(%TreeConfig{} = options), do: GenServer.start_link(__MODULE__, options)

  @impl true
  def init(options) do
    :ok = Work.subscribe_work_item_views()
    {:ok, options}
  end

  @impl true
  def handle_info({:work_item_view, work_item_id}, options) do
    if Registry.lookup(options.registry, work_item_id) == [],
      do: Dispatcher.ensure(options, work_item_id)

    {:noreply, options}
  end
end
