defmodule Matara.Execution.LlmWorker do
  @moduledoc "The Worker of one Work Item that does its work through an agent on a Workbench."
  use GenServer, restart: :temporary

  alias Matara.Access.Scope
  alias Matara.Execution.AgentSession
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Workbench

  require Logger

  @max_delay to_timeout(second: 30)
  @stop_wait to_timeout(second: 1)

  def start(args),
    do: DynamicSupervisor.start_child(Matara.Execution.WorkerSupervisor, {__MODULE__, args})

  def start_link(args), do: GenServer.start_link(__MODULE__, args, name: via(args.work_item_id))

  def via(work_item_id), do: {:via, Registry, {Matara.Execution.Registry, work_item_id}}

  @impl true
  def init(args) do
    Process.flag(:trap_exit, true)
    WorkbenchProviders.subscribe_to_workbench_provider(args.provider_id)
    WorkbenchProviders.subscribe_to_workbench_provider_deletion(args.provider_id)
    WorkbenchProviders.subscribe_to_agent(args.provider_id, args.workbench_id)

    state =
      Map.merge(args, %{
        stage: :creating_pending,
        session: nil,
        received: 0,
        sent: 0,
        outbox: %{},
        timer: nil,
        deadline: System.monotonic_time(:millisecond) + remaining(args),
        delay: retry_ms(),
        action: nil,
        blocker_raised?: false,
        destroyed?: false
      })

    {:ok, state, {:continue, if(args.resume, do: :resume, else: :create)}}
  end

  @impl true
  def handle_continue(:create, state) do
    case WorkerScope.assign(state.work_item_id) do
      :ok -> create(state)
      {:error, reason} -> {:stop, {:shutdown, {:cannot_assign, reason}}, state}
    end
  end

  def handle_continue(:resume, state), do: resume(%{state | stage: :resuming})

  @impl true
  def handle_call({:write, line}, _from, state) do
    seq = state.sent + 1

    WorkbenchProviders.send_agent_message(
      Scope.system(),
      state.provider_id,
      state.workbench_id,
      seq,
      line
    )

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
      :creating ->
        {:noreply, state}

      :ready ->
        start_session(state)

      :failed ->
        close(state, {:blocker, "workbench_failed", workbench.message || "The Workbench failed."})
    end
  end

  def handle_info({:ready_timeout, ref}, %{timer: {ref, _}, stage: stage} = state)
      when stage in [:creating, :resuming] do
    close(
      state,
      {:blocker, "workbench_failed",
       "The Workbench was not ready after #{div(ready_after(), 60_000)} minutes."}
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
        %{workbench_id: id, stage: :agent_running} = state
      ),
      do:
        close(
          state,
          {:blocker, "agent_exited", "The agent exited#{if code, do: " with code #{code}"}."}
        )

  def handle_info(:workbench_provider_deleted, state) do
    Workbenches.delete(state.workbench_id)
    {:stop, {:shutdown, :provider_deleted}, state}
  end

  def handle_info({:workbench_provider, _id, :connected}, state), do: connected(state)

  def handle_info(:retry, state), do: connected(state)

  def handle_info({:session_ended, session, :done}, %{session: session} = state),
    do: close(state, :done)

  def handle_info(
        {:session_ended, session, {:blocker, reason, detail}},
        %{session: session} = state
      ), do: close(state, {:blocker, reason, detail})

  def handle_info({:EXIT, session, reason}, %{session: session, stage: :agent_running} = state)
      when reason != :normal,
      do:
        close(state, {:blocker, "agent_failed", "The agent session crashed: #{inspect(reason)}"})

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: stop_session(state)

  defp connected(%{stage: :creating_pending} = state), do: create(state)
  defp connected(%{stage: stage} = state) when stage in [:creating, :resuming], do: resume(state)
  defp connected(%{stage: :starting} = state), do: start_session(state)
  defp connected(%{stage: :agent_running} = state), do: reattach(state)
  defp connected(%{stage: :closing} = state), do: finish_closing(state)

  defp create(state) do
    case WorkbenchProviders.create_workbench(
           Scope.system(),
           state.provider_id,
           state.workbench_id,
           state.offer
         ) do
      :ok ->
        {:noreply, arm_timer(%{state | stage: :creating})}

      {:error, reason} ->
        if connection_problem?(reason),
          do: {:noreply, wait(state)},
          else:
            close(
              state,
              {:blocker, "workbench_failed",
               "The Workbench could not be created: #{inspect(reason)}"}
            )
    end
  end

  defp resume(state) do
    case WorkbenchProviders.list_workbenches(Scope.system(), state.provider_id) do
      {:ok, listed} -> resume(state, Enum.find(listed, &(&1.id == state.workbench_id)))
      {:error, _reason} -> {:noreply, wait(state)}
    end
  end

  defp resume(state, nil) do
    Workbenches.delete(state.workbench_id)
    {:stop, {:shutdown, :workbench_gone}, state}
  end

  defp resume(state, %Workbench{state: :ready}), do: start_session(state)

  defp resume(state, %Workbench{state: :failed} = workbench),
    do: close(state, {:blocker, "workbench_failed", workbench.message || "The Workbench failed."})

  defp resume(state, %Workbench{state: :creating}),
    do: {:noreply, arm_timer(%{state | stage: :creating})}

  defp start_session(state) do
    state = state |> cancel_timer() |> stop_session_state()

    with :ok <-
           WorkbenchProviders.start_agent(
             Scope.system(),
             state.provider_id,
             state.workbench_id,
             state.harness
           ),
         {:ok, _last_received} <-
           WorkbenchProviders.attach_agent(
             Scope.system(),
             state.provider_id,
             state.workbench_id,
             0
           ) do
      {:ok, session} =
        AgentSession.start_link(%{
          owner: self(),
          work_item_id: state.work_item_id,
          settings: state.settings
        })

      {:noreply, %{state | stage: :agent_running, session: session, delay: retry_ms()}}
    else
      {:error, reason} ->
        if connection_problem?(reason),
          do: {:noreply, wait(%{state | stage: :starting})},
          else:
            close(
              state,
              {:blocker, "agent_start_failed",
               "The agent could not be started: #{inspect(reason)}"}
            )
    end
  end

  defp reattach(state) do
    case WorkbenchProviders.attach_agent(
           Scope.system(),
           state.provider_id,
           state.workbench_id,
           state.received
         ) do
      {:ok, theirs} ->
        {:noreply, resend(state, theirs)}

      {:error, reason} ->
        if connection_problem?(reason), do: {:noreply, wait(state)}, else: start_session(state)
    end
  end

  defp resend(state, theirs) do
    for seq <- (theirs + 1)..state.sent//1,
        do:
          WorkbenchProviders.send_agent_message(
            Scope.system(),
            state.provider_id,
            state.workbench_id,
            seq,
            Map.fetch!(state.outbox, seq)
          )

    %{state | outbox: Map.reject(state.outbox, fn {seq, _line} -> seq <= theirs end)}
  end

  defp close(state, action) do
    state =
      state
      |> cancel_timer()
      |> stop_session_state()
      |> Map.merge(%{stage: :closing, action: action, delay: retry_ms()})

    finish_closing(state)
  end

  defp finish_closing(state) do
    state = state |> destroy() |> raise_blocker()

    if state.destroyed? and (state.action == :done or state.blocker_raised?),
      do: {:stop, :normal, state},
      else: {:noreply, wait(state)}
  end

  defp destroy(%{destroyed?: true} = state), do: state

  defp destroy(state) do
    case WorkbenchProviders.destroy_workbench(
           Scope.system(),
           state.provider_id,
           state.workbench_id
         ) do
      :ok ->
        Workbenches.delete(state.workbench_id)
        %{state | destroyed?: true}

      {:error, reason} ->
        Logger.warning("Could not destroy Workbench #{state.workbench_id}: #{inspect(reason)}")
        state
    end
  end

  defp raise_blocker(%{action: {:blocker, reason, detail}, blocker_raised?: false} = state) do
    case WorkerScope.raise_blocker(state.work_item_id, reason, detail) do
      :ok ->
        %{state | blocker_raised?: true}

      {:error, error} ->
        Logger.warning("Could not raise a Blocker on #{state.work_item_id}: #{inspect(error)}")
        state
    end
  end

  defp raise_blocker(state), do: state

  defp wait(state) do
    Process.send_after(self(), :retry, state.delay)
    %{state | delay: min(state.delay * 2, @max_delay)}
  end

  defp arm_timer(%{timer: nil} = state) do
    ref = make_ref()
    left = max(state.deadline - System.monotonic_time(:millisecond), 0)
    %{state | timer: {ref, Process.send_after(self(), {:ready_timeout, ref}, left)}}
  end

  defp arm_timer(state), do: state

  defp cancel_timer(%{timer: {_ref, timer}} = state) do
    Process.cancel_timer(timer)
    %{state | timer: nil}
  end

  defp cancel_timer(state), do: state

  defp stop_session_state(state) do
    stop_session(state)
    %{state | session: nil, received: 0, sent: 0, outbox: %{}}
  end

  defp stop_session(%{session: session}) when is_pid(session) do
    ref = Process.monitor(session)
    send(session, :interrupt_acp)

    receive do
      {:DOWN, ^ref, :process, ^session, _reason} -> :ok
    after
      @stop_wait -> Process.exit(session, :kill)
    end
  end

  defp stop_session(_state), do: :ok

  defp connection_problem?(reason), do: reason in [:not_connected, :timeout]

  defp remaining(%{inserted_at: %DateTime{} = at}),
    do: max(ready_after() - DateTime.diff(DateTime.utc_now(), at, :millisecond), 0)

  defp remaining(_args), do: ready_after()

  defp retry_ms, do: Application.fetch_env!(:matara, :execution_wake_retry_ms)
  defp ready_after, do: Application.fetch_env!(:matara, :execution_workbench_ready_after_ms)
end
