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

  @timing_keys ~w(ready_after wake_retry create list start_agent attach stop_agent destroy turn_retry poll fast_poll sweep backoff)a

  def default(overrides \\ []) do
    base = %__MODULE__{
      supervisor: Matara.Execution.Supervisor,
      registry: Matara.Execution.Registry,
      tasks: Matara.Execution.TaskSupervisor,
      workers: Matara.Execution.WorkerSupervisor,
      dispatcher: Matara.Execution.Dispatcher,
      waiting: :execution_waiting,
      mcp_server: Application.fetch_env!(:matara, :execution_mcp_server),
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
      mcp_server: Application.fetch_env!(:matara, :execution_mcp_server),
      timings: timings_from_env()
    }

    apply_overrides(base, overrides)
  end

  defp apply_overrides(options, overrides) do
    {timings, rest} = Keyword.pop(overrides, :timings, [])
    options = struct!(options, rest)
    %{options | timings: struct!(options.timings, timings)}
  end

  defp timings_from_env do
    values = for key <- @timing_keys, do: {key, Application.fetch_env!(:matara, env_key(key))}
    struct!(Timings, values)
  end

  defp env_key(:ready_after), do: :execution_workbench_ready_after_ms
  defp env_key(:wake_retry), do: :execution_wake_retry_ms
  defp env_key(:create), do: :execution_create_ms
  defp env_key(:list), do: :execution_list_ms
  defp env_key(:start_agent), do: :execution_start_agent_ms
  defp env_key(:attach), do: :execution_attach_ms
  defp env_key(:stop_agent), do: :execution_stop_agent_ms
  defp env_key(:destroy), do: :execution_destroy_ms
  defp env_key(:turn_retry), do: :execution_turn_retry_ms
  defp env_key(:poll), do: :execution_poll_ms
  defp env_key(:fast_poll), do: :execution_fast_poll_ms
  defp env_key(:sweep), do: :execution_sweep_ms
  defp env_key(:backoff), do: :execution_backoff_ms
end
