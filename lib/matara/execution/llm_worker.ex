defmodule Matara.Execution.LlmWorker do
  @moduledoc "The Worker of one Work Item that does its work through an agent on a Workbench."
  use GenServer, restart: :temporary

  alias Matara.Access.Scope
  alias Matara.Execution.Conversation
  alias Matara.Execution.Prompts
  alias Matara.Execution.Spend
  alias Matara.Execution.ToolHandler
  alias Matara.Execution.Waker
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Workbench

  require Logger

  @max_delay to_timeout(second: 30)
  @retries 3
  @running_states ~w(in_handoff in_work)
  @tasks Matara.Execution.TaskSupervisor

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
        timer: nil,
        deadline: System.monotonic_time(:millisecond) + remaining(args),
        delay: retry_ms(),
        action: nil,
        blocker_raised?: false,
        destroyed?: false,
        system: nil,
        conv_ref: nil,
        ready?: false,
        intro: nil,
        prepend?: false,
        turn: :idle,
        retries: 0,
        reported: 0,
        tools: %{},
        poll: nil,
        waker: nil,
        subscribed?: false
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
        run(state)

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

  def handle_info(:workbench_provider_deleted, state) do
    Conversation.close(state.work_item_id)
    Workbenches.delete(state.workbench_id)
    {:stop, {:shutdown, :provider_deleted}, state}
  end

  def handle_info({:workbench_provider, _id, :connected}, state), do: connected(state)
  def handle_info(:retry, state), do: connected(state)

  def handle_info({:conversation, _pid, event}, %{stage: :running} = state),
    do: conversation_event(event, state)

  def handle_info(
        {:DOWN, ref, :process, _pid, _reason},
        %{conv_ref: ref, stage: :running} = state
      ) do
    Process.send_after(self(), :retry, retry_ms())
    {:noreply, %{state | conv_ref: nil, ready?: false, stage: :starting}}
  end

  def handle_info({:waker, waker, status}, %{waker: waker} = state),
    do: {:noreply, %{state | subscribed?: status == :ok}}

  def handle_info(:wake, %{stage: :running} = state), do: decide(state)
  def handle_info(:poll, %{stage: :running} = state), do: decide(%{state | poll: nil})

  def handle_info({:retry_turn, text}, %{stage: :running} = state),
    do: prompt(%{state | turn: :idle}, text)

  def handle_info({ref, reply}, %{tools: tools} = state) when is_map_key(tools, ref) do
    Process.demonitor(ref, [:flush])
    {id, tools} = Map.pop(tools, ref)
    Conversation.answer(state.work_item_id, id, reply)
    {:noreply, %{state | tools: tools}}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %{tools: tools} = state)
      when is_map_key(tools, ref) do
    {id, tools} = Map.pop(tools, ref)

    Conversation.answer(
      state.work_item_id,
      id,
      {:error, -32_603, "Internal error: #{inspect(reason)}"}
    )

    {:noreply, %{state | tools: tools}}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp connected(%{stage: :creating_pending} = state), do: create(state)
  defp connected(%{stage: stage} = state) when stage in [:creating, :resuming], do: resume(state)
  defp connected(%{stage: :starting} = state), do: run(state)
  defp connected(%{stage: :closing} = state), do: finish_closing(state)
  defp connected(state), do: {:noreply, state}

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
    Conversation.close(state.work_item_id)
    Workbenches.delete(state.workbench_id)
    {:stop, {:shutdown, :workbench_gone}, state}
  end

  defp resume(state, %Workbench{state: :ready}), do: run(state)

  defp resume(state, %Workbench{state: :failed} = workbench),
    do: close(state, {:blocker, "workbench_failed", workbench.message || "The Workbench failed."})

  defp resume(state, %Workbench{state: :creating}),
    do: {:noreply, arm_timer(%{state | stage: :creating})}

  defp run(state) do
    state = cancel_timer(state)

    with {:ok, state} <- ensure_system(state),
         {:ok, state, outcome} <- join(state) do
      state = %{state | stage: :running, delay: retry_ms()}
      if outcome, do: turn_ended(state, outcome), else: decide(state)
    else
      {:error, _reason} ->
        {:noreply, wait(%{state | stage: :starting})}
    end
  end

  defp ensure_system(%{system: system} = state) when is_binary(system), do: {:ok, state}

  defp ensure_system(state) do
    with {:ok, view} <- worker_view(state) do
      {:ok, %{state | system: Prompts.system(view)}}
    end
  end

  defp worker_view(state),
    do: Work.fetch_worker_view(WorkerScope.scope(state.work_item_id), state.work_item_id)

  defp join(state) do
    args =
      Map.take(state, [:work_item_id, :workbench_id, :provider_id, :harness, :settings, :system])

    started =
      case Conversation.start(args) do
        {:ok, pid} -> {:ok, pid}
        {:error, {:already_started, pid}} -> {:ok, pid}
        {:error, reason} -> {:error, reason}
      end

    with {:ok, pid} <- started,
         {:ok, snapshot} <- Conversation.join(state.work_item_id) do
      state = start_waker(%{state | conv_ref: Process.monitor(pid)})
      {:ok, apply_snapshot(state, snapshot), snapshot.outcome}
    end
  end

  defp start_waker(%{waker: nil} = state),
    do: %{state | waker: Waker.start_link(self(), state.work_item_id)}

  defp start_waker(state), do: state

  defp apply_snapshot(state, snapshot) do
    state = %{
      state
      | ready?: snapshot.ready?,
        intro: snapshot.intro,
        prepend?: snapshot.prepend_system?,
        reported: snapshot.reported,
        turn: if(snapshot.prompting?, do: :prompting, else: :idle)
    }

    Enum.reduce(snapshot.tools, state, &start_tool/2)
  end

  defp conversation_event(:restarted, state),
    do: {:noreply, %{state | turn: :idle, ready?: false, intro: nil, retries: 0}}

  defp conversation_event({:ready, ready}, state),
    do:
      decide(%{
        state
        | ready?: true,
          intro: ready.intro,
          prepend?: ready.prepend_system?,
          reported: ready.reported
      })

  defp conversation_event({:tool_request, id, params}, state),
    do: {:noreply, start_tool({id, params}, state)}

  defp conversation_event({:cost, cost}, state) do
    reported = Spend.observe(state.work_item_id, state.settings["model"], state.reported, cost)
    if reported != state.reported, do: Conversation.report(state.work_item_id, reported)
    {:noreply, %{state | reported: reported}}
  end

  defp conversation_event({:turn_ended, outcome}, state), do: turn_ended(state, outcome)

  defp conversation_event({:failed, :workbench_gone}, state) do
    Conversation.close(state.work_item_id)
    Workbenches.delete(state.workbench_id)
    {:stop, {:shutdown, :workbench_gone}, state}
  end

  defp conversation_event({:failed, reason}, state), do: close(state, failure(reason))

  defp failure(:mcp_unsupported),
    do:
      {:blocker, "harness_unsupported",
       "The Harness cannot work with Matara: it does not declare agentCapabilities.mcpCapabilities.acp."}

  defp failure({:unsupported, message}), do: {:blocker, "harness_unsupported", message}

  defp failure(:too_many_stops),
    do:
      {:blocker, "agent_restarted_too_often",
       "The agent had to be stopped and started again three times within ten minutes."}

  defp failure({:agent_exited, code}),
    do: {:blocker, "agent_exited", "The agent exited#{if code, do: " with code #{code}"}."}

  defp failure({:agent_start_failed, reason}),
    do: {:blocker, "agent_start_failed", "The agent could not be started: #{inspect(reason)}"}

  defp failure(reason),
    do: {:blocker, "agent_failed", "The agent session failed: #{inspect(reason)}"}

  defp turn_ended(state, :ok), do: decide(%{state | turn: :idle, retries: 0})

  defp turn_ended(state, {:failed, cause}) do
    if state.retries >= @retries do
      close(
        state,
        {:blocker, "gave_up",
         "The agent failed #{@retries + 1} Turns in a row: #{inspect(cause)}"}
      )
    else
      text = Prompts.continue_after(inspect(cause))
      Process.send_after(self(), {:retry_turn, text}, turn_retry_ms() * (state.retries + 1))
      {:noreply, %{state | turn: :retrying, retries: state.retries + 1}}
    end
  end

  defp decide(%{ready?: true, turn: :idle} = state) do
    case Work.fetch_worker_wake(WorkerScope.scope(state.work_item_id), state.work_item_id) do
      {:ok, %{ended: true}} ->
        close(state, :done)

      {:ok, %{state: item_state, unread: unread}} when item_state in @running_states ->
        cond do
          state.intro != nil -> introduce(state)
          is_integer(unread) and unread > 0 -> prompt(state, Prompts.wake(unread))
          true -> {:noreply, schedule_poll(state)}
        end

      {:ok, _idle} ->
        {:noreply, schedule_poll(state)}

      {:error, reason} ->
        close(
          state,
          {:blocker, "agent_failed", "The Work Item could not be read: #{inspect(reason)}"}
        )
    end
  end

  defp decide(state), do: {:noreply, state}

  defp introduce(state) do
    case worker_view(state) do
      {:ok, view} ->
        text =
          case state.intro do
            :first -> Prompts.first_prompt(view)
            :restarted -> Prompts.restarted()
          end

        text = if state.prepend?, do: state.system <> "\n\n" <> text, else: text

        case Conversation.prompt(state.work_item_id, text, true) do
          :ok -> {:noreply, %{state | turn: :prompting, intro: nil}}
          {:error, :already_introduced} -> {:noreply, schedule_poll(%{state | intro: nil})}
          {:error, :too_large} -> too_large(state)
          {:error, _busy} -> {:noreply, schedule_poll(state)}
        end

      {:error, _reason} ->
        {:noreply, schedule_poll(state)}
    end
  end

  defp prompt(state, text) do
    case Conversation.prompt(state.work_item_id, text) do
      :ok -> {:noreply, %{state | turn: :prompting}}
      {:error, :too_large} -> too_large(state)
      {:error, _busy} -> {:noreply, schedule_poll(state)}
    end
  end

  defp too_large(state),
    do: close(state, {:blocker, "agent_failed", "A message to the agent was too large to send."})

  defp schedule_poll(%{poll: timer} = state) do
    if is_reference(timer), do: Process.cancel_timer(timer)
    interval = if state.subscribed?, do: poll_ms(), else: fast_poll_ms()
    %{state | poll: Process.send_after(self(), :poll, interval)}
  end

  defp start_tool({id, params}, state) do
    if id in Map.values(state.tools) do
      state
    else
      handler = ToolHandler.handler(state.work_item_id)
      task = Task.Supervisor.async_nolink(@tasks, fn -> handler.("mcp/message", params) end)
      %{state | tools: Map.put(state.tools, task.ref, id)}
    end
  end

  defp close(%{stage: :closing} = state, _action), do: {:noreply, state}

  defp close(state, action) do
    state =
      state
      |> cancel_timer()
      |> Map.merge(%{stage: :closing, action: action, delay: retry_ms(), ready?: false})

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
        Conversation.close(state.work_item_id)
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

  defp connection_problem?(reason), do: reason in [:not_connected, :timeout]

  defp remaining(%{inserted_at: %DateTime{} = at}),
    do: max(ready_after() - DateTime.diff(DateTime.utc_now(), at, :millisecond), 0)

  defp remaining(_args), do: ready_after()

  defp retry_ms, do: Application.fetch_env!(:matara, :execution_wake_retry_ms)
  defp turn_retry_ms, do: Application.fetch_env!(:matara, :execution_turn_retry_ms)
  defp poll_ms, do: Application.fetch_env!(:matara, :execution_poll_ms)
  defp fast_poll_ms, do: Application.fetch_env!(:matara, :execution_fast_poll_ms)
  defp ready_after, do: Application.fetch_env!(:matara, :execution_workbench_ready_after_ms)
end
