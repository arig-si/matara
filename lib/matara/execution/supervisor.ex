defmodule Matara.Execution.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Execution.Dispatcher
  alias Matara.Execution.SetupDrops
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.WorkItemWakeups

  def child_spec(%TreeConfig{} = options),
    do: %{id: options.supervisor, start: {__MODULE__, :start_link, [options]}, type: :supervisor}

  def start_link(%TreeConfig{} = options),
    do: Supervisor.start_link(__MODULE__, options, name: options.supervisor)

  @impl true
  def init(%TreeConfig{} = options) do
    SetupDrops.new(options.setup_drops)

    children =
      [
        {Registry, keys: :unique, name: options.registry},
        {Task.Supervisor, name: options.tasks},
        {DynamicSupervisor, name: options.workers, strategy: :one_for_one}
      ] ++ dispatcher(options) ++ wakeups(options)

    Supervisor.init(children, strategy: :rest_for_one)
  end

  defp dispatcher(%TreeConfig{dispatcher?: true} = options), do: [{Dispatcher, options}]
  defp dispatcher(%TreeConfig{dispatcher?: false}), do: []

  defp wakeups(%TreeConfig{wakeups?: true} = options), do: [{WorkItemWakeups, options}]
  defp wakeups(%TreeConfig{wakeups?: false}), do: []
end
