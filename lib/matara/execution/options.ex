defmodule Matara.Execution.Options do
  @moduledoc "Where an Execution tree finds its parts, and how patient it is. It is passed to every process of the tree, so a test can run a tree of its own."

  defmodule Timings do
    @moduledoc false
    @enforce_keys [
      :ready_after,
      :wake_retry,
      :create,
      :list,
      :start_agent,
      :attach,
      :stop_agent,
      :destroy,
      :turn_retry,
      :poll,
      :fast_poll,
      :sweep,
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
    :waiting,
    :mcp_server,
    :timings,
    callers: [],
    dispatcher?: true,
    handler?: false
  ]

  def default(overrides \\ []) do
    base = %__MODULE__{
      supervisor: Matara.Execution.Supervisor,
      registry: Matara.Execution.Registry,
      tasks: Matara.Execution.TaskSupervisor,
      workers: Matara.Execution.WorkerSupervisor,
      dispatcher: Matara.Execution.Dispatcher,
      waiting: :execution_waiting,
      mcp_server: Keyword.fetch!(config(), :mcp_server),
      timings: timings_from_env()
    }

    apply_overrides(base, overrides)
  end

  def unique(overrides \\ []) do
    n = System.unique_integer([:positive])
    name = fn part -> :"execution_#{part}_#{n}" end

    base = %__MODULE__{
      supervisor: name.(:supervisor),
      registry: name.(:registry),
      tasks: name.(:tasks),
      workers: name.(:workers),
      dispatcher: name.(:dispatcher),
      waiting: name.(:waiting),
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
