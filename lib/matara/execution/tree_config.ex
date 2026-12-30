defmodule Matara.Execution.TreeConfig do
  @moduledoc "Where an Execution tree finds its parts, and how patient it is. It is passed to every process of the tree, so a test can run a tree of its own."

  defmodule Timings do
    @moduledoc false
    @enforce_keys [
      :ready_after,
      :wake_retry,
      :create,
      :list,
      :prepare,
      :setup,
      :inference,
      :start_agent,
      :attach,
      :stop_agent,
      :destroy,
      :turn_retry,
      :poll,
      :resync,
      :ack,
      :backoff
    ]
    defstruct @enforce_keys
  end

  defstruct [
    :supervisor,
    :registry,
    :tasks,
    :workers,
    :dispatcher,
    :setup_drops,
    :endpoint,
    :mcp_server,
    :timings,
    :extensions,
    callers: [],
    dispatcher?: true,
    wakeups?: false
  ]

  def default(overrides \\ []) do
    base = %__MODULE__{
      supervisor: Matara.Execution.Supervisor,
      extensions: Matara.Extensions.connection_manager(),
      registry: Matara.Execution.Registry,
      tasks: Matara.Execution.TaskSupervisor,
      workers: Matara.Execution.WorkerSupervisor,
      dispatcher: Matara.Execution.Dispatcher,
      setup_drops: :execution_setup_drops,
      endpoint: Keyword.fetch!(config(), :endpoint),
      mcp_server: Keyword.fetch!(config(), :mcp_server),
      timings: timings_from_env()
    }

    apply_overrides(base, overrides)
  end

  defp apply_overrides(options, overrides) do
    {timings, rest} = Keyword.pop(overrides, :timings, [])
    options = struct!(options, rest)
    %{options | timings: struct!(options.timings, timings)}
  end

  defp timings_from_env, do: struct!(Timings, Keyword.fetch!(config(), :timings))

  defp config, do: Application.fetch_env!(:matara, Matara.Execution)
end
