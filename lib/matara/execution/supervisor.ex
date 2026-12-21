defmodule Matara.Execution.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.EventStore
  alias Matara.Execution.Dispatcher
  alias Matara.Execution.EventHandlers.WorkItemWakeups
  alias Matara.Execution.Options

  def child_spec(%Options{} = options),
    do: %{id: options.supervisor, start: {__MODULE__, :start_link, [options]}, type: :supervisor}

  def start_link(%Options{} = options),
    do: Supervisor.start_link(__MODULE__, options, name: options.supervisor)

  @impl true
  def init(%Options{} = options) do
    children =
      [
        {Registry, keys: :unique, name: options.registry},
        {Task.Supervisor, name: options.tasks},
        {DynamicSupervisor, name: options.workers, strategy: :one_for_one}
      ] ++ dispatcher(options) ++ handler(options)

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp dispatcher(%Options{dispatcher?: true} = options), do: [{Dispatcher, options}]
  defp dispatcher(%Options{dispatcher?: false}), do: []

  defp handler(%Options{handler?: true} = options),
    do: [EventStore.subscriber_spec(WorkItemWakeups.event_handler(options))]

  defp handler(%Options{handler?: false}), do: []
end
