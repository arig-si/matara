defmodule Matara.Execution.Conversation do
  @moduledoc "The process that carries the ACP conversation with one Workbench's agent; the conversation itself is `Matara.Execution.Acp`."
  use GenServer, restart: :transient

  alias Matara.Access.Scope
  alias Matara.Execution.Acp
  alias Matara.Execution.Conversations
  alias Matara.Execution.ProviderErrors
  alias Matara.WorkbenchProviders

  @registry Matara.Execution.ConversationRegistry
  @supervisor Matara.Execution.ConversationSupervisor
  @max_delay to_timeout(second: 30)
  @flush_ms 200

  def start(args), do: DynamicSupervisor.start_child(@supervisor, {__MODULE__, args})

  def start_link(args), do: GenServer.start_link(__MODULE__, args, name: via(args.work_item_id))

  def via(work_item_id), do: {:via, Registry, {@registry, work_item_id}}

  def join(work_item_id, logic \\ self()), do: call(work_item_id, {:join, logic})
  def status(work_item_id), do: call(work_item_id, :status)
  def prompt(work_item_id, text, intro? \\ false), do: call(work_item_id, {:prompt, text, intro?})

  def answer(work_item_id, request_id, reply),
    do: call(work_item_id, {:answer, request_id, reply})

  def report(work_item_id, nano), do: call(work_item_id, {:report, nano})
  def close(work_item_id), do: call(work_item_id, :close)

  defp call(work_item_id, message) do
    GenServer.call(via(work_item_id), message, 60_000)
  catch
    :exit, _reason -> {:error, :not_running}
  end

  @impl true
  def init(args) do
    Process.flag(:trap_exit, true)
    WorkbenchProviders.subscribe_to_workbench_provider(args.provider_id)
    WorkbenchProviders.subscribe_to_agent(args.provider_id, args.workbench_id)

    {record, step} =
      case Conversations.fetch(args.workbench_id) do
        nil -> {Conversations.insert(args.workbench_id, args.work_item_id), :start}
        %{phase: :start} = record -> {record, :start}
        record -> {record, :attach}
      end

    state =
      Map.merge(args, %{
        record: record,
        step: step,
        delay: retry_ms(),
        attempts: 0,
        logic: nil,
        logic_ref: nil,
        outcome: nil,
        failed: nil,
        dirty?: false
      })

    {:ok, state, {:continue, :proceed}}
  end

  @impl true
  def handle_continue(:proceed, state), do: {:noreply, proceed(state)}

  @impl true
  def handle_call({:join, logic}, _from, state) do
    if state.logic_ref, do: Process.demonitor(state.logic_ref, [:flush])
    state = %{state | logic: logic, logic_ref: Process.monitor(logic)}
    snapshot = snapshot(state)
    if state.failed, do: send(logic, {:conversation, self(), {:failed, state.failed}})
    {:reply, {:ok, snapshot}, %{state | outcome: nil}}
  end

  def handle_call(:status, _from, state), do: {:reply, {:ok, snapshot(state)}, state}

  def handle_call({:prompt, _text, _intro?}, _from, %{step: step} = state) when step != :running,
    do: {:reply, {:error, :busy}, state}

  def handle_call({:prompt, text, intro?}, _from, state) do
    case Acp.prompt(state.record, text, intro?) do
      {:ok, step} -> {:reply, :ok, apply_step(state, step)}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:answer, key, reply}, _from, state) do
    case Acp.answer(state.record, key, reply) do
      {:ok, step} -> {:reply, :ok, apply_step(state, step)}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  def handle_call({:report, nano}, _from, state) do
    state = %{state | record: %{state.record | reported_nano: nano}}
    Conversations.save(state.record, [])
    {:reply, :ok, %{state | dirty?: false}}
  end

  def handle_call(:close, _from, state) do
    Conversations.delete(state.workbench_id)
    {:stop, :normal, :ok, %{state | dirty?: false}}
  end

  @impl true
  def handle_info(
        {:workbench_provider, _id, {:client_message, id, seq, text}},
        %{workbench_id: id, step: :running} = state
      ) do
    context = %{settings: state.settings, system: state.system}

    case Acp.receive_message(state.record, seq, text, context) do
      :duplicate -> {:noreply, state}
      :gap -> {:noreply, proceed(%{state | step: :attach})}
      {:ok, step} -> {:noreply, apply_step(state, step)}
    end
  end

  def handle_info(
        {:workbench_provider, _id, {:agent_exited, id, code}},
        %{workbench_id: id, step: step} = state
      )
      when step != :failed, do: {:noreply, fail(state, {:agent_exited, code})}

  def handle_info({:workbench_provider, _id, :connected}, %{step: :running} = state),
    do: {:noreply, proceed(%{state | step: :attach})}

  def handle_info({:workbench_provider, _id, :connected}, %{step: step} = state)
      when step in [:start, :attach, :restart, :restart_without_stop],
      do: {:noreply, proceed(state)}

  def handle_info(:retry, %{step: step} = state) when step != :running and step != :failed,
    do: {:noreply, proceed(state)}

  def handle_info(:flush, state), do: {:noreply, flush(state)}

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{logic_ref: ref} = state),
    do: {:noreply, %{state | logic: nil, logic_ref: nil}}

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state), do: flush(state)

  defp proceed(%{step: :start} = state) do
    with :ok <- start_agent(state),
         {:ok, theirs} <- attach(state, 0) do
      if theirs == 0 do
        state |> apply_step(Acp.begin(state.record)) |> Map.merge(%{step: :running, attempts: 0})
      else
        restart(%{state | step: :restart})
      end
    else
      {:error, reason} -> trouble(state, reason, :start)
    end
  end

  defp proceed(%{step: :attach} = state) do
    case attach(state, state.record.received) do
      {:ok, theirs} -> resend(%{state | step: :running, delay: retry_ms(), attempts: 0}, theirs)
      {:error, reason} -> trouble(state, reason, :attach)
    end
  end

  defp proceed(%{step: step} = state) when step in [:restart, :restart_without_stop],
    do: restart(state)

  defp proceed(state), do: state

  defp start_agent(state),
    do:
      WorkbenchProviders.start_agent(
        Scope.system(),
        state.provider_id,
        state.workbench_id,
        state.harness
      )

  defp attach(state, last_received),
    do:
      WorkbenchProviders.attach_agent(
        Scope.system(),
        state.provider_id,
        state.workbench_id,
        last_received
      )

  defp stop_agent(state),
    do: WorkbenchProviders.stop_agent(Scope.system(), state.provider_id, state.workbench_id)

  defp resend(state, theirs) do
    Conversations.confirm(state.workbench_id, theirs)

    for {seq, line} <- Conversations.messages_after(state.workbench_id, theirs),
        do: send_line(state, seq, line)

    state
  end

  defp trouble(state, reason, step) do
    case ProviderErrors.classify(reason) do
      :connection -> wait(%{state | step: step})
      :unknown_agent -> restart(%{state | step: :restart_without_stop})
      :gone -> restart(%{state | step: :restart})
      {:fatal, reason} -> fail(state, reason)
      :refused -> refused(state, reason, step)
    end
  end

  defp refused(state, reason, step) do
    case ProviderErrors.refusal(state.attempts) do
      :give_up -> fail(state, {:provider_refused, reason})
      :retry -> wait(%{state | step: step, attempts: state.attempts + 1})
    end
  end

  defp restart(state) do
    case Acp.restart_allowed(state.record, System.system_time(:millisecond)) do
      {:error, :too_many_stops} ->
        fail(state, :too_many_stops)

      {:ok, stops} ->
        stop_and_reset(state, stops)
    end
  end

  defp stop_and_reset(%{step: :restart_without_stop} = state, stops),
    do: reset_and_start(state, stops ++ [System.system_time(:millisecond)])

  defp stop_and_reset(state, stops) do
    case stop_agent(state) do
      :ok ->
        drop_client_messages(state.workbench_id)
        reset_and_start(state, stops ++ [System.system_time(:millisecond)])

      {:error, reason} ->
        if ProviderErrors.classify(reason) == :connection,
          do: wait(%{state | step: :restart}),
          else: refused(state, reason, :restart)
    end
  end

  defp drop_client_messages(workbench_id) do
    receive do
      {:workbench_provider, _id, {:client_message, ^workbench_id, _seq, _text}} ->
        drop_client_messages(workbench_id)
    after
      0 -> :ok
    end
  end

  defp reset_and_start(state, stops) do
    record = Acp.restarted(state.record, stops)
    Conversations.reset(state.workbench_id, record)

    %{state | record: record, step: :start, outcome: nil, attempts: 0}
    |> deliver([:restarted])
    |> proceed()
  end

  defp wait(state) do
    Process.send_after(self(), :retry, state.delay)
    %{state | delay: min(state.delay * 2, @max_delay)}
  end

  defp fail(state, reason),
    do: deliver(%{state | step: :failed, failed: reason}, [{:failed, reason}])

  defp snapshot(state) do
    record = state.record

    %{
      ready?: record.phase == :ready,
      intro: record.intro,
      prompting?: record.request_kind == :prompt,
      tools:
        for({_key, %{"id" => id, "params" => params}} <- record.pending_tools, do: {id, params}),
      outcome: state.outcome,
      reported: record.reported_nano,
      prepend_system?: record.system_in_prompt
    }
  end

  defp apply_step(state, %Acp.Step{record: record, out: out, effects: effects}) do
    state = %{state | record: record}

    state =
      if out == [] do
        mark_dirty(state)
      else
        Conversations.save(record, out)
        for {seq, line} <- out, do: send_line(state, seq, line)
        %{state | dirty?: false}
      end

    effects
    |> Enum.reduce(state, fn
      {:failed, reason}, state -> %{state | step: :failed, failed: reason}
      _effect, state -> state
    end)
    |> deliver(effects)
  end

  defp mark_dirty(%{dirty?: true} = state), do: state

  defp mark_dirty(state) do
    Process.send_after(self(), :flush, @flush_ms)
    %{state | dirty?: true}
  end

  defp flush(%{dirty?: false} = state), do: state

  defp flush(state) do
    Conversations.save(state.record, [])
    %{state | dirty?: false}
  end

  defp send_line(state, seq, line),
    do:
      WorkbenchProviders.send_agent_message(
        Scope.system(),
        state.provider_id,
        state.workbench_id,
        seq,
        line
      )

  defp deliver(state, events) do
    Enum.reduce(events, state, fn event, state ->
      cond do
        state.logic ->
          send(state.logic, {:conversation, self(), event})
          state

        match?({:turn_ended, _}, event) ->
          %{state | outcome: elem(event, 1)}

        true ->
          state
      end
    end)
  end

  defp retry_ms, do: Application.fetch_env!(:matara, :execution_wake_retry_ms)
end
