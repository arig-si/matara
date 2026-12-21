defmodule Matara.Execution.LlmWorker do
  @moduledoc "The Worker of one Work Item that does its work through an agent on a Workbench."
  use GenServer, restart: :temporary

  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Workbench

  require Logger

  def start(args),
    do: DynamicSupervisor.start_child(Matara.Execution.WorkerSupervisor, {__MODULE__, args})

  def start_link(args), do: GenServer.start_link(__MODULE__, args)

  @impl true
  def init(args) do
    WorkbenchProviders.subscribe_to_workbench_provider(args.provider_id)
    {:ok, Map.put(args, :stage, :creating), {:continue, :create}}
  end

  @impl true
  def handle_continue(:create, state) do
    :ok = WorkerScope.assign(state.work_item_id)

    case WorkbenchProviders.create_workbench(state.provider_id, state.workbench_id, state.offer) do
      :ok ->
        timer = Process.send_after(self(), :ready_timeout, ready_after())
        {:noreply, Map.put(state, :timer, timer)}

      {:error, reason} ->
        fail(state, "workbench_failed", "The Workbench could not be created: #{inspect(reason)}")
    end
  end

  @impl true
  def handle_info(
        {:workbench_provider, _id, {:workbench_changed, %Workbench{id: id} = workbench}},
        %{workbench_id: id, stage: :creating} = state
      ) do
    Workbenches.update(id,
      state: workbench.state,
      reference: workbench.reference,
      message: workbench.message
    )

    case workbench.state do
      :creating -> {:noreply, state}
      :ready -> ready(state)
      :failed -> fail(state, "workbench_failed", workbench.message || "The Workbench failed.")
    end
  end

  def handle_info(:ready_timeout, %{stage: :creating} = state),
    do:
      fail(
        state,
        "workbench_failed",
        "The Workbench was not ready after #{div(ready_after(), 60_000)} minutes."
      )

  def handle_info(_message, state), do: {:noreply, state}

  defp ready(state) do
    Process.cancel_timer(state.timer)

    case WorkbenchProviders.start_agent(state.provider_id, state.workbench_id, state.harness) do
      :ok ->
        {:noreply, %{state | stage: :agent_started}}

      {:error, reason} ->
        fail(state, "agent_start_failed", "The agent could not be started: #{inspect(reason)}")
    end
  end

  defp fail(state, reason, detail) do
    destroy(state)
    :ok = WorkerScope.raise_blocker(state.work_item_id, reason, detail)
    {:stop, :normal, state}
  end

  defp destroy(state) do
    case WorkbenchProviders.destroy_workbench(state.provider_id, state.workbench_id) do
      :ok ->
        Workbenches.delete(state.workbench_id)

      {:error, error} ->
        Logger.warning("Could not destroy Workbench #{state.workbench_id}: #{inspect(error)}")
    end
  end

  defp ready_after, do: Application.fetch_env!(:matara, :execution_workbench_ready_after_ms)
end
