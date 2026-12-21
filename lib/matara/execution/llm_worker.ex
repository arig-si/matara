defmodule Matara.Execution.LlmWorker do
  @moduledoc "The Worker of one Work Item that does its work through an agent on a Workbench."
  use GenServer, restart: :temporary

  alias Matara.Execution.AgentSession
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
    Process.flag(:trap_exit, true)
    WorkbenchProviders.subscribe_to_workbench_provider(args.provider_id)

    state =
      Map.merge(args, %{stage: :creating, session: nil, received: 0, sent: 0, outbox: %{}})

    {:ok, state, {:continue, :create}}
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
  def handle_call({:write, line}, _from, state) do
    seq = state.sent + 1
    WorkbenchProviders.send_agent_message(state.provider_id, state.workbench_id, seq, line)
    {:reply, :ok, %{state | sent: seq, outbox: Map.put(state.outbox, seq, line)}}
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

  def handle_info(:ready_timeout, %{stage: :creating} = state) do
    fail(
      state,
      "workbench_failed",
      "The Workbench was not ready after #{div(ready_after(), 60_000)} minutes."
    )
  end

  def handle_info(
        {:workbench_provider, _id, {:client_message, id, seq, message}},
        %{workbench_id: id, session: session} = state
      )
      when is_pid(session) and seq == state.received + 1 do
    send(session, {session, {:data, {:eol, message}}})
    {:noreply, %{state | received: seq}}
  end

  def handle_info(
        {:workbench_provider, _id, {:agent_exited, id, code}},
        %{workbench_id: id} = state
      ), do: fail(state, "agent_exited", "The agent exited#{if code, do: " with code #{code}"}.")

  def handle_info({:session_ended, :done}, state) do
    stop_session(state)
    destroy(state)
    {:stop, :normal, state}
  end

  def handle_info({:session_ended, {:blocker, reason, detail}}, state),
    do: fail(state, reason, detail)

  def handle_info({:EXIT, session, reason}, %{session: session} = state) when reason != :normal,
    do: fail(state, "agent_failed", "The agent session crashed: #{inspect(reason)}")

  def handle_info(_message, state), do: {:noreply, state}

  defp ready(state) do
    Process.cancel_timer(state.timer)

    with :ok <-
           WorkbenchProviders.start_agent(state.provider_id, state.workbench_id, state.harness),
         {:ok, _last_received} <-
           WorkbenchProviders.attach_agent(state.provider_id, state.workbench_id, 0) do
      {:ok, session} =
        AgentSession.start_link(%{
          owner: self(),
          work_item_id: state.work_item_id,
          settings: state.settings
        })

      {:noreply, %{state | stage: :agent_running, session: session}}
    else
      {:error, reason} ->
        fail(state, "agent_start_failed", "The agent could not be started: #{inspect(reason)}")
    end
  end

  @impl true
  def terminate(_reason, state), do: stop_session(state)

  defp stop_session(%{session: session}) when is_pid(session), do: Process.exit(session, :kill)
  defp stop_session(_state), do: :ok

  defp fail(state, reason, detail) do
    stop_session(state)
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
