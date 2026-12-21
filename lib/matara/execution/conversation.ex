defmodule Matara.Execution.Conversation do
  @moduledoc "The ACP conversation with one Workbench's agent, which outlives the logic that drives it."
  use GenServer, restart: :transient

  alias ACP.SessionSettings
  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result
  alias Matara.Access.Scope
  alias Matara.Execution.Conversations
  alias Matara.Execution.ToolHandler
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.ProviderError

  @registry Matara.Execution.ConversationRegistry
  @supervisor Matara.Execution.ConversationSupervisor
  @cwd "/workspace"
  @server "matara"
  @stop_window to_timeout(minute: 10)
  @max_stops 2
  @max_delay to_timeout(second: 30)
  @flush_ms 200
  @max_attempts 3
  @max_line 7_900_000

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
        %{phase: "start"} = record -> {record, :start}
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
        out: [],
        events: [],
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

  def handle_call({:prompt, text, intro?}, _from, state) do
    record = state.record

    cond do
      intro? and is_nil(record.intro) ->
        {:reply, {:error, :already_introduced}, state}

      byte_size(text) > @max_line - 1_000 ->
        {:reply, {:error, :too_large}, state}

      record.phase == "ready" and is_nil(record.in_flight) and state.step == :running ->
        state =
          state
          |> put_record(turns: record.turns + 1, intro: if(intro?, do: nil, else: record.intro))
          |> request("session/prompt", prompt_params(state, text), "prompt")
          |> commit()

        {:reply, :ok, state}

      true ->
        {:reply, {:error, :busy}, state}
    end
  end

  def handle_call({:answer, request_id, reply}, _from, state) do
    key = to_string(request_id)

    case Map.pop(state.record.pending_tools, key) do
      {nil, _tools} ->
        {:reply, {:error, :unknown_request}, state}

      {%{"id" => id}, tools} ->
        state = state |> put_record(pending_tools: tools) |> respond(id, reply) |> commit()
        {:reply, :ok, state}
    end
  end

  def handle_call({:report, nano}, _from, state) do
    state = put_record(state, reported_nano: nano)
    Conversations.save(state.workbench_id, columns(state.record))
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
      ), do: {:noreply, state |> client_message(seq, text) |> commit()}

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
        state
        |> put_record(phase: "initializing")
        |> handshake()
        |> Map.merge(%{step: :running, attempts: 0})
        |> commit()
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

  defp resend(state, theirs) do
    Conversations.confirm(state.workbench_id, theirs)

    for {seq, line} <- Conversations.messages_after(state.workbench_id, theirs),
        do: send_line(state, seq, line)

    state
  end

  defp trouble(state, reason, step) do
    case classify(reason) do
      :connection -> wait(%{state | step: step})
      :unknown_agent -> restart(%{state | step: :restart_without_stop})
      :gone -> restart(%{state | step: :restart})
      {:fatal, reason} -> fail(state, reason)
      :refused -> refused(state, reason, step)
    end
  end

  defp refused(state, reason, step) do
    if state.attempts + 1 >= @max_attempts,
      do: fail(state, {:provider_refused, reason}),
      else: wait(%{state | step: step, attempts: state.attempts + 1})
  end

  defp classify(reason) when reason in [:not_connected, :timeout], do: :connection
  defp classify(%ProviderError{code: -32_005}), do: :unknown_agent
  defp classify(%ProviderError{code: code}) when code in [-32_006, -32_602], do: :gone
  defp classify(%ProviderError{code: -32_003} = error), do: {:fatal, {:agent_start_failed, error}}
  defp classify(%ProviderError{code: -32_004}), do: {:fatal, :workbench_gone}
  defp classify(_other), do: :refused

  defp restart(state) do
    stops = recent_stops(state)

    cond do
      length(stops) >= @max_stops ->
        fail(state, :too_many_stops)

      state.step == :restart_without_stop ->
        reset_and_start(state, stops ++ [System.system_time(:millisecond)])

      true ->
        case stop_agent(state) do
          :ok ->
            drop_client_messages(state.workbench_id)
            reset_and_start(state, stops ++ [System.system_time(:millisecond)])

          {:error, reason} ->
            if classify(reason) == :connection,
              do: wait(%{state | step: :restart}),
              else: refused(state, reason, :restart)
        end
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

  defp recent_stops(state) do
    now = System.system_time(:millisecond)
    Enum.filter(state.record.stops, &(now - &1 < @stop_window))
  end

  defp stop_agent(state),
    do: WorkbenchProviders.stop_agent(Scope.system(), state.provider_id, state.workbench_id)

  defp reset_and_start(state, stops) do
    changes = %{
      phase: "start",
      intro: "restarted",
      sent: 0,
      received: 0,
      next_request: 1,
      in_flight: nil,
      pending_tools: %{},
      stops: stops,
      caps: %{},
      generation: state.record.generation + 1
    }

    Conversations.reset(state.workbench_id, changes)
    record = struct(state.record, changes)

    proceed(%{
      state
      | record: record,
        step: :start,
        out: [],
        events: [:restarted],
        outcome: nil,
        attempts: 0
    })
  end

  defp wait(state) do
    Process.send_after(self(), :retry, state.delay)
    %{state | delay: min(state.delay * 2, @max_delay)}
  end

  defp fail(state, reason) do
    %{state | step: :failed, failed: reason} |> event({:failed, reason}) |> commit()
  end

  defp snapshot(state) do
    record = state.record

    %{
      ready?: record.phase == "ready",
      intro: intro(record.intro),
      prompting?: match?(%{"kind" => "prompt"}, record.in_flight),
      tools:
        for({_key, %{"id" => id, "params" => params}} <- record.pending_tools, do: {id, params}),
      outcome: state.outcome,
      reported: record.reported_nano,
      prepend_system?: record.caps["system_in_prompt"] == true
    }
  end

  defp intro("first"), do: :first
  defp intro("restarted"), do: :restarted
  defp intro(_other), do: nil

  defp handshake(state) do
    intro = if state.record.intro == "restarted", do: "restarted", else: "first"

    state
    |> put_record(intro: intro)
    |> request("initialize", %{protocolVersion: 1, clientCapabilities: %{}}, "initialize")
  end

  defp client_message(state, seq, text) do
    received = state.record.received

    cond do
      seq <= received -> state
      seq == received + 1 -> state |> put_record(received: seq) |> handle_text(text)
      true -> proceed(%{state | step: :attach})
    end
  end

  defp handle_text(state, text) do
    with {:ok, decoded} <- JSONRPC.decode(text),
         {:ok, message} <- JSONRPC.parse(decoded) do
      handle_message(state, message)
    else
      _invalid -> state
    end
  end

  defp handle_message(state, %Result{id: id, result: result}),
    do: answered(state, id, {:ok, result})

  defp handle_message(state, %Error{id: id} = error), do: answered(state, id, {:error, error})

  defp handle_message(state, %Request{id: id, method: "mcp/message", params: params}) do
    key = "#{state.record.generation}:#{id}"
    tools = Map.put(state.record.pending_tools, key, %{"id" => id, "params" => params})
    state |> put_record(pending_tools: tools) |> event({:tool_request, key, params})
  end

  defp handle_message(state, %Request{
         id: id,
         method: "session/request_permission",
         params: params
       }), do: respond(state, id, ToolHandler.permission(params))

  defp handle_message(state, %Request{id: id}),
    do: respond(state, id, {:error, -32_601, "Method not found"})

  defp handle_message(state, %Notification{
         method: "session/update",
         params: %{"update" => %{"sessionUpdate" => "usage_update", "cost" => cost}}
       }), do: event(state, {:cost, cost})

  defp handle_message(state, %Notification{}), do: state

  defp answered(%{record: %{in_flight: %{"id" => id, "kind" => kind}}} = state, id, outcome) do
    state = put_record(state, in_flight: nil)
    on_answer(state, kind, outcome)
  end

  defp answered(state, _id, _outcome), do: state

  defp on_answer(state, "initialize", {:ok, %{"protocolVersion" => 1} = result}) do
    capabilities = result["agentCapabilities"] || %{}
    session = capabilities["sessionCapabilities"] || %{}

    if get_in(capabilities, ["mcpCapabilities", "acp"]) == true do
      caps = %{"resume" => session["resume"] not in [nil, false], "session" => session}
      state = put_record(state, caps: caps)
      begin_session(state, caps)
    else
      fail_now(state, :mcp_unsupported)
    end
  end

  defp on_answer(state, "initialize", _other), do: fail_now(state, {:rpc, "initialize", :invalid})

  defp on_answer(state, "session", {:ok, result}) do
    session_id = result["sessionId"] || state.record.session_id

    if is_binary(session_id) do
      state
      |> put_record(session_id: session_id, phase: "configuring")
      |> configure(result["configOptions"])
    else
      fail_now(state, {:rpc, "session", :invalid})
    end
  end

  defp on_answer(state, "configure", {:ok, result}) do
    model = state.settings["model"]

    if is_nil(result["configOptions"]) or confirmed?(result["configOptions"], model),
      do: ready(state),
      else:
        fail_now(
          state,
          {:unsupported, "Agent could not confirm the requested model config option"}
        )
  end

  defp on_answer(state, "prompt", {:ok, %{"stopReason" => "end_turn"}}),
    do: event(state, {:turn_ended, :ok})

  defp on_answer(state, "prompt", {:ok, result}),
    do: event(state, {:turn_ended, {:failed, {:incomplete, result["stopReason"]}}})

  defp on_answer(state, "prompt", {:error, %Error{code: code, message: message}}),
    do: event(state, {:turn_ended, {:failed, {:rpc, code, message}}})

  defp on_answer(state, kind, {:error, %Error{code: code, message: message}}),
    do: fail_now(state, {:rpc, kind, code, message})

  defp on_answer(state, kind, _other), do: fail_now(state, {:rpc, kind, :invalid})

  defp begin_session(state, caps) do
    record = state.record
    mcp = [%{type: "acp", name: @server, serverId: @server}]

    if record.intro == "restarted" and caps["resume"] and is_binary(record.session_id) do
      request(
        state,
        "session/resume",
        %{sessionId: record.session_id, cwd: @cwd, mcpServers: mcp},
        "session"
      )
    else
      {params, prepend} =
        SessionSettings.new_session_request(
          %SessionSettings{system_prompt: state.system},
          caps["session"] || %{},
          %{cwd: @cwd, mcpServers: mcp}
        )

      state
      |> put_record(caps: Map.put(caps, "system_in_prompt", prepend != nil), reported_nano: 0)
      |> request("session/new", params, "session")
    end
  end

  defp configure(state, config_options) do
    model = state.settings["model"]

    cond do
      not is_binary(model) -> ready(state)
      confirmed?(config_options, model) -> ready(state)
      true -> select_model(state, config_options, model)
    end
  end

  defp select_model(state, nil, model) do
    params = %{
      sessionId: state.record.session_id,
      configId: "model",
      type: "select",
      value: model
    }

    request(state, "session/set_config_option", params, "configure")
  end

  defp select_model(state, config_options, model) do
    option = model_option(config_options)

    if option && offered?(option["options"], model) do
      params = %{
        sessionId: state.record.session_id,
        configId: option["id"],
        type: "select",
        value: model
      }

      request(state, "session/set_config_option", params, "configure")
    else
      fail_now(state, {:unsupported, "Agent could not confirm the requested model config option"})
    end
  end

  defp model_option(options) when is_list(options),
    do: Enum.find(options, &(&1["category"] == "model" and &1["type"] == "select"))

  defp model_option(_options), do: nil

  defp confirmed?(options, model) do
    match?(%{"currentValue" => ^model}, model_option(options))
  end

  defp offered?(options, value) when is_list(options) do
    Enum.any?(options, fn
      %{"value" => ^value} -> true
      %{"options" => group} -> offered?(group, value)
      _ -> false
    end)
  end

  defp offered?(_options, _value), do: false

  defp ready(state) do
    state = put_record(state, phase: "ready")

    event(
      state,
      {:ready,
       %{
         intro: intro(state.record.intro),
         prepend_system?: state.record.caps["system_in_prompt"] == true,
         reported: state.record.reported_nano
       }}
    )
  end

  defp fail_now(state, reason),
    do: event(%{state | step: :failed, failed: reason}, {:failed, reason})

  defp prompt_params(state, text),
    do: %{sessionId: state.record.session_id, prompt: [%{type: "text", text: text}]}

  defp request(state, method, params, kind) do
    id = state.record.next_request
    line = JSONRPC.encode(%Request{id: id, method: method, params: params})

    state
    |> put_record(next_request: id + 1, in_flight: %{"id" => id, "kind" => kind})
    |> queue(line)
  end

  defp respond(state, id, {:mcp, result}) do
    line = JSONRPC.encode(%Result{id: id, result: %{result: result}})

    if byte_size(line) > @max_line,
      do: respond(state, id, {:error, -32_603, "The tool result is too large to send"}),
      else: queue(state, line)
  end

  defp respond(state, id, :cancelled),
    do: queue(state, JSONRPC.encode(%Result{id: id, result: %{outcome: %{outcome: "cancelled"}}}))

  defp respond(state, id, {:selected, option_id}),
    do:
      queue(
        state,
        JSONRPC.encode(%Result{
          id: id,
          result: %{outcome: %{outcome: "selected", optionId: option_id}}
        })
      )

  defp respond(state, id, {:error, code, message}),
    do: queue(state, JSONRPC.encode(%Error{id: id, code: code, message: message}))

  defp queue(state, line), do: %{state | out: state.out ++ [line]}

  defp event(state, event), do: %{state | events: state.events ++ [event]}

  defp put_record(state, changes), do: %{state | record: struct(state.record, changes)}

  defp mark_dirty(%{dirty?: true} = state), do: state

  defp mark_dirty(state) do
    Process.send_after(self(), :flush, @flush_ms)
    %{state | dirty?: true}
  end

  defp flush(%{dirty?: false} = state), do: state

  defp flush(state) do
    Conversations.save(state.workbench_id, columns(state.record))
    %{state | dirty?: false}
  end

  defp columns(record), do: Map.take(record, Matara.Execution.ConversationRecord.columns())

  defp commit(state), do: state |> persist_and_send() |> deliver()

  defp persist_and_send(%{out: []} = state), do: mark_dirty(state)

  defp persist_and_send(state) do
    first = state.record.sent + 1
    lines = state.out |> Enum.with_index(first) |> Enum.map(fn {line, seq} -> {seq, line} end)
    state = put_record(state, sent: first + length(lines) - 1)

    Conversations.save(state.workbench_id, columns(state.record), lines)
    for {seq, line} <- lines, do: send_line(state, seq, line)
    %{state | out: [], dirty?: false}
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

  defp deliver(%{events: events} = state) do
    Enum.reduce(events, %{state | events: []}, fn event, state ->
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
