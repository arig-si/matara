defmodule Matara.Execution.WorkItemWakeups do
  @moduledoc false
  use GenServer

  alias Matara.Execution.Dispatcher
  alias Matara.Execution.TreeConfig
  alias Matara.Work

  def start_link(%TreeConfig{} = options), do: GenServer.start_link(__MODULE__, options)

  @impl true
  def init(options) do
    Process.put(:"$callers", options.callers)
    :ok = Work.subscribe_work_item_views()
    :ok = Work.subscribe_work_item_blockers()
    {:ok, options}
  end

  @impl true
  def handle_info({view, work_item_id}, options)
      when view in [:work_item_view, :work_item_blockers] do
    if known?(work_item_id), do: Dispatcher.ensure(options, work_item_id)
    {:noreply, options}
  end

  defp known?(work_item_id), do: match?({:ok, _item}, Work.fetch_work_item(work_item_id))
end
