defmodule Matara.Execution.AgentSession do
  @moduledoc "One ACP session with the agent of a Work Item, and the Turns Matara prompts it for."

  alias ACP.Client
  alias ACP.SessionSettings
  alias Matara.Execution.Prompts
  alias Matara.Execution.ToolHandler
  alias Matara.Execution.Waker
  alias Matara.Execution.WorkerScope
  alias Matara.Work

  @retries 3
  @cwd "/workspace"
  @turn_timeout to_timeout(hour: 6)

  def start_link(args), do: Task.start_link(fn -> run(args) end)

  defp run(args) do
    scope = WorkerScope.scope(args.work_item_id)

    case fetch_view(scope, args.work_item_id, 20) do
      {:ok, view} ->
        send(args.owner, {:session_ended, self(), outcome(session(args, view))})

      {:error, reason} ->
        detail = "The Work Item could not be read: #{inspect(reason)}"
        send(args.owner, {:session_ended, self(), {:blocker, "agent_failed", detail}})
    end
  end

  defp fetch_view(scope, work_item_id, attempts) do
    case Work.fetch_worker_view(scope, work_item_id) do
      {:error, :not_found} when attempts > 1 ->
        Process.sleep(250)
        fetch_view(scope, work_item_id, attempts - 1)

      result ->
        result
    end
  end

  defp session(args, view) do
    owner = args.owner
    system = Prompts.system(view)
    connect = fn -> {self(), fn line -> GenServer.call(owner, {:write, line}, :infinity) end} end

    Client.with_session(
      {:stream, connect},
      @cwd,
      ["matara"],
      ToolHandler.handler(args.work_item_id),
      fn session -> turns(session, args, view, system) end,
      session_settings: settings(args.settings, system),
      timeout: timeout()
    )
  end

  defp settings(settings, system) do
    selections =
      case settings do
        %{"model" => model} when is_binary(model) -> [{{"category", "model"}, model}]
        _ -> []
      end

    %SessionSettings{system_prompt: system, config_selections: selections}
  end

  defp outcome(:done), do: :done
  defp outcome({:gave_up, reason}), do: {:blocker, "gave_up", reason}

  defp outcome({:error, :mcp_unsupported}),
    do:
      {:blocker, "harness_unsupported",
       "The Harness cannot work with Matara: it does not declare agentCapabilities.mcpCapabilities.acp."}

  defp outcome({:unsupported, message}), do: {:blocker, "harness_unsupported", message}

  defp outcome({:error, {:exit, code}}),
    do: {:blocker, "agent_exited", "The agent exited with #{inspect(code)}."}

  defp outcome({:error, reason}),
    do: {:blocker, "agent_failed", "The agent session failed: #{inspect(reason)}"}

  defp turns(session, args, view, system) do
    first = Prompts.first_prompt(view)
    first = if session.prompt_instructions, do: system <> "\n\n" <> first, else: first

    state = %{
      session: session,
      work_item_id: args.work_item_id,
      turn: 1,
      reported: 0,
      model: args.settings["model"],
      waker: Waker.start_link(self(), args.work_item_id),
      subscribed?: false
    }

    loop(state, first, 0)
  end

  defp loop(state, prompt, retries) do
    case Work.fetch_worker_wake(WorkerScope.scope(state.work_item_id), state.work_item_id) do
      {:ok, %{ended: true}} ->
        :done

      {:ok, %{state: item_state}} when item_state in ["in_work", "in_handoff"] ->
        prompt(state, prompt, retries)

      {:ok, _idle} ->
        wait(state)

      {:error, reason} ->
        {:error, {:work, reason}}
    end
  end

  defp prompt(state, prompt, retries) do
    observer = {state.reported, &observe(state, &1, &2)}

    case Client.prompt(state.session, prompt, state.turn,
           observer: observer,
           timeout: @turn_timeout
         ) do
      {:ok, answer} ->
        wait(%{state | turn: state.turn + 1, reported: answer.observer_state})

      {:interrupted, _text} ->
        :done

      {:failed, failure} ->
        retry(%{state | reported: failure.observer_state}, failure.cause, retries)

      {:error, {:incomplete, _}} = error ->
        retry(state, error, retries)

      {:error, _} = error ->
        error
    end
  end

  defp retry(_state, cause, retries) when retries >= @retries,
    do: {:gave_up, "The agent failed #{@retries + 1} Turns in a row: #{inspect(cause)}"}

  defp retry(state, cause, retries) do
    Process.sleep(retry_ms() * (retries + 1))
    loop(%{state | turn: state.turn + 1}, Prompts.continue_after(inspect(cause)), retries + 1)
  end

  defp wait(state) do
    state = subscribed(state)

    case Client.await_interrupt(state.session, poll_ms(state)) do
      :interrupted -> :done
      {:error, _} = error -> error
      reason when reason in [:timeout, :woken] -> check(state)
    end
  end

  defp subscribed(%{waker: waker} = state) do
    receive do
      {:waker, ^waker, status} -> %{state | subscribed?: status == :ok}
    after
      0 -> state
    end
  end

  defp poll_ms(%{subscribed?: true}), do: Application.fetch_env!(:matara, :execution_poll_ms)
  defp poll_ms(_state), do: Application.fetch_env!(:matara, :execution_fast_poll_ms)

  defp check(state) do
    case Work.fetch_worker_wake(WorkerScope.scope(state.work_item_id), state.work_item_id) do
      {:ok, %{ended: true}} ->
        :done

      {:ok, %{state: item_state, unread: unread}}
      when item_state in ["in_work", "in_handoff"] and is_integer(unread) and unread > 0 ->
        loop(state, Prompts.wake(unread), 0)

      {:ok, _} ->
        wait(state)

      {:error, reason} ->
        {:error, {:work, reason}}
    end
  end

  defp observe(state, reported, {:cost, %{"amount" => amount, "currency" => "USD"}, _meta})
       when is_number(amount) do
    total = round(amount * 1_000_000_000)

    if total > reported do
      WorkerScope.report_spend(state.work_item_id, total - reported, state.model)
      total
    else
      reported
    end
  end

  defp observe(_state, reported, _event), do: reported

  defp timeout, do: Application.fetch_env!(:matara, :execution_acp_timeout_ms)
  defp retry_ms, do: Application.fetch_env!(:matara, :execution_turn_retry_ms)
end
