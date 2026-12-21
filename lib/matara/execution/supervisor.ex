defmodule Matara.Execution.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.EventHandlers

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children =
      [
        {Registry, keys: :unique, name: Matara.Execution.Registry},
        {Task.Supervisor, name: Matara.Execution.TaskSupervisor},
        {Registry, keys: :unique, name: Matara.Execution.ConversationRegistry},
        {DynamicSupervisor,
         name: Matara.Execution.ConversationSupervisor,
         strategy: :one_for_one,
         max_restarts: 100,
         max_seconds: 10},
        {DynamicSupervisor, name: Matara.Execution.WorkerSupervisor, strategy: :one_for_one}
      ] ++ running()

    Supervisor.init(children, strategy: :one_for_one)
  end

  defp running do
    if Environment.sandbox?() or Environment.iex?() do
      []
    else
      [Dispatcher, EventStore.subscriber_spec(EventHandlers.WorkItemWakeups.event_handler())]
    end
  end
end
