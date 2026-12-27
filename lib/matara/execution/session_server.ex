defmodule Matara.Execution.SessionServer do
  @moduledoc "One session on its Workbench: one process, one state machine, from placing the Workbench to destroying it."
  @behaviour :gen_statem

  alias Matara.Access.Scope
  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.Backoff
  alias Matara.Execution.Failures
  alias Matara.Execution.Inference
  alias Matara.Execution.ProviderReplies
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Execution.ServerEvents
  alias Matara.Execution.SessionEvents
  alias Matara.Execution.Sessions
  alias Matara.Execution.Setup
  alias Matara.Execution.SetupDrops
  alias Matara.Execution.Telemetry
  alias Matara.Execution.ToolHandler
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Workbenches
  alias Matara.Extensions
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Workbench

  require Logger

  @max_setup_drops 3

  defmodule Data do
    @moduledoc false
    @enforce_keys [
      :options,
      :session,
      :workbench_id,
      :provider_id,
      :offer
    ]
    defstruct [
      :options,
      :session,
      :workbench_id,
      :provider_id,
      :offer,
      :access_token,
      :deadline,
      :link,
      :request,
      :action,
      :restart,
      :prompt_span,
      :agent_started_at,
      steps: [],
      delay: 0,
      attempts: 0,
      silences: 0,
      relist?: false,
      mode: :fresh,
      dirty?: false,
      confirmed: 0,
      acks: %{sent: 0, at: nil, timer: nil},
      tools: %{}
    ]
  end

  @flush_ms 200

  def child_spec(args),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [args]}, restart: :temporary}

  def start(%TreeConfig{} = options, args) do
    args = Map.put(args, :options, options)
    DynamicSupervisor.start_child(options.workers, child_spec(args))
  end

  def start_link(args),
    do: :gen_statem.start_link(via(args.options, args.session.id), __MODULE__, args, [])

  def via(%TreeConfig{registry: registry}, session_id),
    do: {:via, Registry, {registry, to_string(session_id)}}

  def whereis(%TreeConfig{} = options, session_id),
    do: GenServer.whereis(via(options, session_id))

  def status(options, session_id) do
    :gen_statem.call(via(options, session_id), :status, 60_000)
  catch
    :exit, _reason -> {:error, :not_running}
  end

  @impl true
  def callback_mode, do: [:handle_event_function, :state_enter]

  @impl true
  def init(%{session: session, workbench: workbench, options: options} = args) do
    Process.put(:"$callers", options.callers)
    workbench_id = to_string(workbench.id)
    WorkbenchProviders.subscribe_to_workbench_provider(workbench.provider_id)
    WorkbenchProviders.subscribe_to_workbench_provider_deletion(workbench.provider_id)
    WorkbenchProviders.subscribe_to_agent(workbench.provider_id, workbench_id)
    Extensions.subscribe_to_faults(options.extensions)
    SessionEvents.subscribe_to_changes()

    data = %Data{
      options: options,
      session: session,
      workbench_id: workbench_id,
      provider_id: workbench.provider_id,
      offer: workbench.offer,
      deadline: System.monotonic_time(:millisecond) + remaining(workbench, options),
      delay: options.timings.wake_retry
    }

    SessionEvents.publish(
      session.id,
      {:server_started, %{workbench_id: workbench_id, recovered?: args.resume}}
    )

    {:ok, if(args.resume, do: :listing, else: :issuing_token), data,
     [{:next_event, :info, {:session_changed, to_string(session.id)}}]}
  end

  @impl true
  def handle_event(:enter, :closing, :closing, _data),
    do: {:keep_state_and_data, [{:state_timeout, 0, :go}]}

  def handle_event(:enter, _old, :closing, data),
    do: {:keep_state, close_cleared(data), [{:state_timeout, 0, :go}]}

  def handle_event(:enter, _old, _state, _data),
    do: {:keep_state_and_data, [{:state_timeout, 0, :go}]}

  def handle_event({:call, from}, :status, state, data),
    do: {:keep_state_and_data, [{:reply, from, {:ok, status_of(state, data)}}]}

  def handle_event(:internal, {:reply, kind, reply}, state, data),
    do: reply(state, kind, reply, data)

  def handle_event(:info, {ref, reply}, _state, %Data{request: {ref, kind, _started}} = data) do
    Process.demonitor(ref, [:flush])
    answered(data, kind, reply)
  end

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, _reason},
        _state,
        %Data{request: {ref, kind, _started}} = data
      ), do: answered(data, kind, {:error, :not_connected})

  def handle_event(
        :state_timeout,
        :no_answer,
        _state,
        %Data{request: {_ref, kind, _started}} = data
      ) do
    request_finished(data, kind, :no_answer)
    no_answer(forget(data), kind)
  end

  def handle_event(:info, {ref, reply}, _state, %Data{tools: tools} = data)
      when is_map_key(tools, ref) do
    Process.demonitor(ref, [:flush])
    {key, tools} = Map.pop(data.tools, ref)
    tool_answered(%{data | tools: tools}, key, reply)
  end

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, reason},
        _state,
        %Data{tools: tools} = data
      )
      when is_map_key(tools, ref) do
    {key, tools} = Map.pop(data.tools, ref)
    reply = {:error, -32_603, "Internal error: #{inspect(reason)}"}
    tool_answered(%{data | tools: tools}, key, reply)
  end

  def handle_event(:info, {ref, _reply}, _state, _data) when is_reference(ref),
    do: :keep_state_and_data

  def handle_event(:info, {:DOWN, _ref, :process, _pid, _reason}, _state, _data),
    do: :keep_state_and_data

  def handle_event(:info, :workbench_provider_deleted, _state, data) do
    stop_prepare(data)
    delete_workbench(data)
    {:stop, {:shutdown, :provider_deleted}}
  end

  def handle_event(:info, {:workbench_provider, _id, :connected}, state, data),
    do: connected(state, data)

  def handle_event(
        :info,
        {:extension_faults, [_ | _] = faults},
        :setting_up,
        %Data{
          request: {_ref, :prepare, _started},
          steps: [%{action: {:prepare, identifier, _}} | _]
        } = data
      ) do
    if Extensions.unavailable?(faults, identifier),
      do: extension_dropped(data),
      else: close(data, :start_over)
  end

  def handle_event(:info, {:extension_faults, [_ | _]}, :setting_up, data),
    do: close(data, :start_over)

  def handle_event(:info, {:extension_faults, _faults}, _state, _data), do: :keep_state_and_data

  def handle_event(:info, {:workbench_provider, _id, :disconnected}, :setting_up, data),
    do: close(data, :start_over)

  def handle_event(:info, {:workbench_provider, _id, :disconnected}, _state, _data),
    do: :keep_state_and_data

  def handle_event(:info, {:workbench_provider, _id, {:offers, _offers}}, _state, _data),
    do: :keep_state_and_data

  def handle_event(
        :info,
        {:workbench_provider, _id, {:workbench_changed, %Workbench{id: id} = workbench}},
        state,
        %Data{workbench_id: id} = data
      ), do: workbench_changed(state, workbench, data)

  def handle_event(
        :info,
        {:workbench_provider, _id, {:agent_exited, id, code}},
        state,
        %Data{workbench_id: id} = data
      ) do
    case ServerEvents.agent_exited(state) do
      :close -> close(data, Failures.agent_exited(code))
      :ignore -> :keep_state_and_data
    end
  end

  def handle_event(
        :info,
        {:workbench_provider, _id, {:client_message, id, seq, text}},
        :attached,
        %Data{workbench_id: id} = data
      ), do: client_message(data, seq, text)

  def handle_event(
        :info,
        {:workbench_provider, _id, {:client_message, id, _seq, _text}},
        state,
        %Data{workbench_id: id}
      )
      when state != :attached, do: :keep_state_and_data

  def handle_event(
        :info,
        {:workbench_provider, _id, {:messages_ack, id, last_received}},
        :attached,
        %Data{workbench_id: id} = data
      ) do
    {data, actions} = data |> confirm(last_received) |> mark_dirty()
    {:keep_state, data, actions}
  end

  def handle_event(
        :info,
        {:workbench_provider, _id, {:messages_ack, id, _last_received}},
        state,
        %Data{workbench_id: id}
      )
      when state != :attached, do: :keep_state_and_data

  def handle_event(:info, :ack_due, :attached, data), do: {:keep_state, acknowledge(data)}
  def handle_event(:info, :ack_due, _state, _data), do: :keep_state_and_data

  def handle_event(:info, {:session_changed, id}, state, data) do
    if id == to_string(data.session.id),
      do: session_changed(state, data),
      else: :keep_state_and_data
  end

  def handle_event({:timeout, :flush}, :flush, _state, data), do: {:keep_state, flush(data)}

  def handle_event(:state_timeout, :retry, _state, _data), do: {:repeat_state_and_data, []}

  def handle_event(:state_timeout, :ready_timeout, :awaiting_ready, data) do
    minutes = div(data.options.timings.ready_after, 60_000)

    close(data, Failures.not_ready(minutes))
  end

  def handle_event(:state_timeout, :go, state, data), do: go(state, data)

  def handle_event(type, content, state, _data) do
    Logger.warning("Unexpected #{inspect(type)} event #{inspect(content)} in #{state}")
    :keep_state_and_data
  end

  defp go(:issuing_token, data) do
    case Workbenches.create_token(data.workbench_id, data.session.principal) do
      {:ok, token} -> {:next_state, :creating, fresh(%{data | access_token: token})}
      {:error, :workbench_gone} -> {:stop, {:shutdown, :workbench_gone}}
    end
  end

  defp go(:creating, data),
    do:
      issue(data, :create, fn ->
        WorkbenchProviders.create_workbench(
          Scope.system(),
          data.provider_id,
          data.workbench_id,
          data.offer,
          data.access_token
        )
      end)

  defp go(:awaiting_ready, data) do
    left = max(data.deadline - System.monotonic_time(:millisecond), 0)
    {:keep_state, fresh(data), [{:state_timeout, left, :ready_timeout}]}
  end

  defp go(:listing, data),
    do:
      issue(data, :list, fn ->
        WorkbenchProviders.list_workbenches(Scope.system(), data.provider_id)
      end)

  defp go(:preparing, data), do: load_link(data)

  defp go(:setting_up, %Data{steps: [%{action: {:exec, command}} | _rest]} = data),
    do:
      issue(data, :setup, fn ->
        WorkbenchProviders.exec_workbench(
          Scope.system(),
          data.provider_id,
          data.workbench_id,
          command
        )
      end)

  defp go(
         :setting_up,
         %Data{steps: [%{action: {:prepare, identifier, params}} = step | rest]} = data
       ) do
    %{tasks: tasks, extensions: connection_manager} = data.options

    task =
      Task.Supervisor.async_nolink(tasks, fn ->
        Setup.prepare(identifier, params, connection_manager)
      end)

    data = %{data | steps: [%{step | task: task.pid} | rest]}

    issue(data, :prepare, fn -> {:ok, task.ref} end)
  end

  defp go(:starting_agent, %Data{session: %{settings: %{"inference" => identifier}}} = data)
       when is_binary(identifier) do
    %{tasks: tasks, extensions: connection_manager, timings: timings} = data.options
    params = Map.put(data.session.context, "model", model(data))

    issue(data, :inference, fn ->
      task =
        Task.Supervisor.async_nolink(tasks, fn ->
          Inference.get(identifier, params, timings.inference, connection_manager)
        end)

      {:ok, task.ref}
    end)
  end

  defp go(:starting_agent, data), do: start_agent(data, nil)

  defp go(:attaching, data),
    do:
      data
      |> agent_clock()
      |> issue(:attach, fn ->
        WorkbenchProviders.attach_agent(
          Scope.system(),
          data.provider_id,
          data.workbench_id,
          cursor(data)
        )
      end)

  defp go(:stopping, data),
    do:
      issue(data, :stop_agent, fn ->
        WorkbenchProviders.stop_agent(Scope.system(), data.provider_id, data.workbench_id)
      end)

  defp go(:attached, data) do
    {data, actions} = data |> start_pending_tools() |> deliver_prompt()
    {:keep_state, data, actions}
  end

  defp go(:closing, data), do: closing_step(data)

  defp start_agent(data, inference) do
    data
    |> agent_clock()
    |> issue(:start_agent, fn ->
      WorkbenchProviders.start_agent(
        Scope.system(),
        data.provider_id,
        data.workbench_id,
        data.session.harness,
        inference
      )
    end)
  end

  defp agent_clock(%Data{agent_started_at: nil} = data),
    do: %{data | agent_started_at: System.monotonic_time()}

  defp agent_clock(data), do: data

  defp issue(data, kind, ask) do
    case ask.() do
      {:ok, ref} ->
        {:keep_state, %{data | request: {ref, kind, System.monotonic_time()}},
         [{:state_timeout, Map.fetch!(data.options.timings, kind), :no_answer}]}

      {:error, reason} ->
        Telemetry.emit(data, [:provider_request, :stop], %{duration: 0}, %{
          kind: kind,
          result: :error
        })

        {:keep_state_and_data, [{:next_event, :internal, {:reply, kind, {:error, reason}}}]}
    end
  end

  defp answered(data, kind, reply) do
    request_finished(data, kind, if(failed?(reply), do: :error, else: :ok))

    {:keep_state, %{data | request: nil, silences: 0},
     [{:state_timeout, :cancel}, {:next_event, :internal, {:reply, kind, reply}}]}
  end

  defp failed?({:error, _reason}), do: true
  defp failed?(_reply), do: false

  defp request_finished(%Data{request: {_ref, _kind, started}} = data, kind, result) do
    Telemetry.emit(
      data,
      [:provider_request, :stop],
      %{duration: Telemetry.since(started)},
      %{
        kind: kind,
        result: result
      }
    )
  end

  defp no_answer(data, kind) do
    decision = ProviderReplies.silence(kind, reply_context(data))
    apply_decision(decision, nil, kind, :no_answer, data)
  end

  defp reply(state, kind, reply, data) do
    decision = ProviderReplies.reply(state, kind, reply, reply_context(data))
    apply_decision(decision, state, kind, reply, data)
  end

  defp reply_context(data) do
    %{
      workbench_id: data.workbench_id,
      mode: data.mode,
      attempts: data.attempts,
      silences: data.silences,
      relist?: data.relist?,
      step: step_name(data)
    }
  end

  defp step_name(%Data{steps: [%{name: name} | _rest]}), do: name
  defp step_name(_data), do: nil

  defp apply_decision({:next, :preparing, changes}, _state, _kind, _reply, data),
    do: {:next_state, :preparing, data |> struct!(changes) |> fresh()}

  defp apply_decision({:next, next, changes}, _state, _kind, _reply, data),
    do: {:next_state, next, struct!(data, changes)}

  defp apply_decision({:retry, changes}, _state, _kind, _reply, data),
    do: retry(struct!(data, changes))

  defp apply_decision({:start_agent, inference}, _state, _kind, _reply, data),
    do: start_agent(data, inference)

  defp apply_decision({:ask_again, changes}, _state, kind, _reply, data) do
    Logger.warning(
      "Workbench Provider #{data.provider_id} did not answer #{kind} for #{data.workbench_id}; asking again"
    )

    retry(struct!(data, changes))
  end

  defp apply_decision({:retry_destroy, reason}, _state, _kind, _reply, data) do
    Logger.warning("Could not destroy Workbench #{data.workbench_id}: #{inspect(reason)}")
    retry(data)
  end

  defp apply_decision(:step_done, _state, _kind, _reply, %Data{steps: [_done]} = data),
    do: set_up(%{data | steps: []})

  defp apply_decision(:step_done, _state, _kind, _reply, %Data{steps: [_done | rest]} = data),
    do: {:repeat_state, %{data | steps: rest}}

  defp apply_decision(:start_over, _state, _kind, _reply, data), do: close(data, :start_over)

  defp apply_decision(:extension_dropped, _state, _kind, _reply, data),
    do: extension_dropped(data)

  defp apply_decision({:close, failure}, _state, _kind, _reply, data), do: close(data, failure)
  defp apply_decision(:replace, _state, _kind, _reply, data), do: replace(data)

  defp apply_decision(:begin_handshake, _state, _kind, _reply, data) do
    {data, actions} = apply_step(data, Acp.begin(data.link))
    {:next_state, :attached, %{data | mode: :rejoin, attempts: 0}, actions}
  end

  defp apply_decision({:rejoin, theirs}, _state, _kind, _reply, data), do: rejoined(data, theirs)
  defp apply_decision({:restart, kind}, _state, _kind, _reply, data), do: restart(data, kind)

  defp apply_decision(:stopped, _state, _kind, _reply, data) do
    drop_client_messages(data.workbench_id)
    stops = elem(data.restart, 1) ++ [System.system_time(:millisecond)]
    reset(data, stops)
  end

  defp apply_decision(:destroyed, _state, _kind, _reply, data), do: destroyed(data)

  defp apply_decision(:ignore, state, kind, reply, _data) do
    Logger.warning("Ignoring a stale #{kind} reply #{inspect(reply)} in #{state}")
    :keep_state_and_data
  end

  defp destroyed(%Data{action: :start_over} = data) do
    data |> delete_workbench() |> tell_destroyed(data)
    {:stop, {:shutdown, :setup_interrupted}}
  end

  defp destroyed(%Data{action: failure} = data) do
    data.session.id |> Sessions.finish(failure, data.options.extensions) |> tell_destroyed(data)
    SetupDrops.clear(data.options.setup_drops, data.session.id)
    {:stop, :normal}
  end

  defp tell_destroyed(nil, _data), do: :ok

  defp tell_destroyed(workbench, data) do
    Telemetry.emit(
      data,
      [:workbench, :destroyed],
      %{lifetime: Telemetry.since_recorded(workbench.inserted_at)}
    )

    SessionEvents.publish(data.session.id, {:workbench_destroyed, data.workbench_id})
  end

  defp delete_workbench(data), do: Workbenches.delete(data.session.id, data.options.extensions)

  defp replace(data) do
    delete_workbench(data)
    {:stop, {:shutdown, :workbench_gone}}
  end

  defp rejoined(data, theirs) do
    RetransmissionBuffer.confirm(data.workbench_id, theirs)

    for {seq, line} <- RetransmissionBuffer.list(data.workbench_id, theirs),
        do: send_line(data, seq, line)

    data = data |> fresh() |> from_link() |> agent_started(:rejoin)
    SessionEvents.publish(data.session.id, :rejoined)
    {:next_state, :attached, data}
  end

  defp from_link(%Data{link: %{prompting: true}} = data), do: start_prompt_span(data)
  defp from_link(data), do: data

  defp agent_started(%Data{agent_started_at: started} = data, mode) when is_integer(started) do
    Telemetry.emit(data, [:agent, :started], %{duration: Telemetry.since(started)}, %{mode: mode})
    %{data | agent_started_at: nil}
  end

  defp agent_started(data, _mode), do: data

  defp model(data), do: data.session.settings["model"]

  defp start_prompt_span(data) do
    meta = %{harness: data.session.harness, model: model(data), prompt: data.link.turns}
    Telemetry.emit(data, [:prompt, :start], %{system_time: System.system_time()}, meta)

    span = %{
      started: System.monotonic_time(),
      reported: data.link.reported_nano,
      prompt: data.link.turns
    }

    %{data | prompt_span: span}
  end

  defp stop_prompt_span(%Data{prompt_span: nil} = data, _outcome), do: data

  defp stop_prompt_span(%Data{prompt_span: span} = data, outcome) do
    Telemetry.emit(
      data,
      [:prompt, :stop],
      %{
        duration: Telemetry.since(span.started),
        cost_nano: data.link.reported_nano - span.reported
      },
      Map.merge(
        %{harness: data.session.harness, model: model(data), prompt: span.prompt},
        result(outcome)
      )
    )

    %{data | prompt_span: nil}
  end

  defp result(:ok), do: %{outcome: :ok, cause: nil}
  defp result({:failed, cause}), do: %{outcome: :failed, cause: cause}

  defp restart(data, kind) do
    case Acp.restart_allowed(data.link, System.system_time(:millisecond)) do
      {:error, :too_many_stops} ->
        close(data, Failures.from_failure(:too_many_stops))

      {:ok, stops} when kind == :no_stop ->
        reset(data, stops ++ [System.system_time(:millisecond)])

      {:ok, stops} ->
        {:next_state, :stopping, %{data | restart: {kind, stops}, attempts: 0}}
    end
  end

  defp reset(data, stops) do
    interruption = Acp.interruption(data.link, data.session.id, DateTime.utc_now())
    link = AcpLinks.reset(data.session.id, Acp.restarted(data.link, stops), interruption)

    {:next_state, :starting_agent,
     %{data | link: link, mode: :fresh, attempts: 0, prompt_span: nil, dirty?: false}}
  end

  defp drop_client_messages(workbench_id) do
    receive do
      {:workbench_provider, _id, {:client_message, ^workbench_id, _seq, _text}} ->
        drop_client_messages(workbench_id)

      {:workbench_provider, _id, {:messages_ack, ^workbench_id, _last_received}} ->
        drop_client_messages(workbench_id)
    after
      0 -> :ok
    end
  end

  defp connected(state, data) do
    case ServerEvents.connected(state, data.request) do
      :ask_again -> {:repeat_state, data, [{:state_timeout, :cancel}]}
      :ignore -> :keep_state_and_data
      :start_over -> close(data, :start_over)
      {:next, :listing} -> {:next_state, :listing, data}
      {:next, :attaching} -> {:next_state, :attaching, %{data | mode: :rejoin}}
    end
  end

  defp workbench_changed(state, %Workbench{} = workbench, data) do
    recorded =
      Workbenches.update(workbench.id,
        state: workbench.state,
        reference: workbench.reference,
        message: workbench.message
      )

    with {:ok, row} <- recorded do
      SessionEvents.publish(data.session.id, {:workbench_changed, row})

      if ServerEvents.workbench_changed(state, row.state) == :ready,
        do:
          Telemetry.emit(data, [:workbench, :ready], %{
            duration: Telemetry.since_recorded(row.inserted_at)
          })
    end

    case ServerEvents.workbench_changed(state, workbench.state) do
      :close -> close(data, Failures.workbench_failed(workbench.message))
      :ready -> {:next_state, :preparing, forget(data)}
      :ignore -> :keep_state_and_data
    end
  end

  defp load_link(data) do
    case AcpLinks.fetch(data.workbench_id) do
      %{client: nil} = link ->
        {:next_state, :starting_agent, %{data | link: link, mode: :fresh}}

      %{} = link ->
        {:next_state, :attaching, %{data | link: link, mode: :rejoin}}

      nil ->
        if Workbenches.setup_started?(data.workbench_id),
          do: close(data, :start_over),
          else: begin_setup(data)
    end
  end

  defp begin_setup(data) do
    case Setup.steps(data.session, data.workbench_id, data.options) do
      {:ok, steps} ->
        Workbenches.update(data.workbench_id, state: :ready, setup_started_at: DateTime.utc_now())
        {:next_state, :setting_up, %{data | steps: steps}}

      :unhealthy ->
        retry(data)

      {:error, {:unregistered, identifier}} ->
        close(data, Failures.extension_unregistered(identifier))

      {:error, {:disabled, identifier}} ->
        close(data, Failures.extension_disabled(identifier))
    end
  end

  defp extension_dropped(%Data{steps: [%{name: name} | _rest]} = data) do
    case SetupDrops.add(data.options.setup_drops, data.session.id) do
      drops when drops < @max_setup_drops -> close(data, :start_over)
      drops -> close(data, Failures.setup_dropped(name, drops))
    end
  end

  defp set_up(data) do
    SetupDrops.clear(data.options.setup_drops, data.session.id)
    link = AcpLinks.insert(data.workbench_id)
    {:next_state, :starting_agent, %{data | link: link, mode: :fresh}}
  end

  defp cursor(%Data{mode: :fresh}), do: 0
  defp cursor(%Data{mode: :rejoin, link: link}), do: link.received

  defp client_message(data, seq, text) do
    context = Map.take(data.session, [:settings, :instructions])

    case Acp.receive_message(data.link, seq, text, context) do
      :duplicate -> :keep_state_and_data
      :gap -> {:next_state, :attaching, %{data | mode: :rejoin}}
      {:ok, step} -> data |> arm_ack() |> step_with_effects(step)
    end
  end

  defp confirm(data, last_received),
    do: %{data | confirmed: Enum.max([data.confirmed, min(last_received, data.link.sent)])}

  defp arm_ack(%Data{acks: %{timer: nil} = acks} = data) do
    due = ack_delay(data)
    %{data | acks: %{acks | timer: Process.send_after(self(), :ack_due, due)}}
  end

  defp arm_ack(data), do: data

  defp ack_delay(%Data{acks: %{at: nil}}), do: 0
  defp ack_delay(data), do: max(data.options.timings.ack - (now_ms() - data.acks.at), 0)

  defp acknowledge(data) do
    data = flush(%{data | acks: %{data.acks | timer: nil}})

    if data.link.received > data.acks.sent do
      WorkbenchProviders.send_messages_ack(
        Scope.system(),
        data.provider_id,
        data.workbench_id,
        data.link.received
      )

      %{data | acks: %{data.acks | sent: data.link.received, at: now_ms()}}
    else
      data
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)

  defp apply_step(data, %Acp.Step{link: link, out: out, effects: effects}, changes \\ []) do
    case {out, Acp.events(effects, data.session.id, model(data), DateTime.utc_now())} do
      {[], []} ->
        mark_dirty(%{data | link: link})

      {out, events} ->
        saved =
          AcpLinks.save_and_record(data.session.id, link, out, data.confirmed, events, changes)

        for {seq, line} <- out, do: send_line(data, seq, line)
        {%{data | link: saved, dirty?: false, confirmed: 0}, []}
    end
  end

  defp step_with_effects(data, %Acp.Step{effects: effects} = step) do
    {data, actions} = apply_step(data, step, dropped_prompt(effects))
    run_effects(effects, data, actions)
  end

  defp dropped_prompt(effects),
    do: if(Keyword.has_key?(effects, :ready), do: [prompt: nil], else: [])

  defp mark_dirty(%Data{dirty?: true} = data), do: {data, []}
  defp mark_dirty(data), do: {%{data | dirty?: true}, [{{:timeout, :flush}, @flush_ms, :flush}]}

  defp flush(%Data{dirty?: false} = data), do: data

  defp flush(data) do
    %{data | link: AcpLinks.save(data.link, [], data.confirmed), dirty?: false, confirmed: 0}
  end

  defp run_effects([], data, actions), do: {:keep_state, data, actions}

  defp run_effects([{:failed, :workbench_gone} | _rest], data, _actions), do: replace(data)

  defp run_effects([{:failed, reason} | _rest], data, actions),
    do: close(data, Failures.from_failure(reason), actions)

  defp run_effects([{:idle, outcome, _text} | rest], data, actions) do
    {data, more} = data |> stop_prompt_span(outcome) |> deliver_prompt()
    run_effects(rest, data, actions ++ more)
  end

  defp run_effects([effect | rest], data, actions),
    do: run_effects(rest, perform(effect, data), actions)

  defp perform({:ready, _opts}, data), do: agent_started(data, :fresh)
  defp perform({:tool_request, key, request}, data), do: start_tool(data, key, request)
  defp perform(_recorded, data), do: data

  defp session_changed(:closing, _data), do: :keep_state_and_data

  defp session_changed(state, data) do
    case Sessions.fetch_open(data.session.id) do
      {:ok, %{close_requested_at: %DateTime{}}} ->
        close(data, nil)

      {:ok, session} when state == :attached ->
        {data, actions} = deliver_prompt(%{data | session: session})
        {:keep_state, data, actions}

      {:ok, session} ->
        {:keep_state, %{data | session: session}}
    end
  end

  defp deliver_prompt(data) do
    with {:ok, %{prompt: text}} when is_binary(text) <- Sessions.fetch_open(data.session.id),
         {:ok, step} <- Acp.prompt(data.link, text, data.session.instructions) do
      {data, actions} = apply_step(data, step, prompt: nil)
      {start_prompt_span(data), actions}
    else
      _nothing_to_send -> {data, []}
    end
  end

  defp start_pending_tools(data) do
    Enum.reduce(Acp.pending_tools(data.link), data, fn {key, request}, data ->
      start_tool(data, key, request)
    end)
  end

  defp start_tool(data, key, request) do
    if key in Map.values(data.tools) do
      data
    else
      handler = ToolHandler.handler(data.session.principal, data.options.mcp_server)
      task = Task.Supervisor.async_nolink(data.options.tasks, fn -> handler.(request) end)
      %{data | tools: Map.put(data.tools, task.ref, key)}
    end
  end

  defp tool_answered(data, key, reply) do
    if data.link do
      case Acp.answer(data.link, key, reply) do
        {:ok, step} ->
          {data, actions} = apply_step(data, step)
          {:keep_state, data, actions}

        {:error, :unknown_request} ->
          {:keep_state, data, []}
      end
    else
      {:keep_state, data, []}
    end
  end

  defp forget(%Data{request: nil} = data), do: data

  defp forget(%Data{request: {ref, _kind, _started}} = data) do
    stop_prepare(data)
    Process.demonitor(ref, [:flush])
    %{data | request: nil}
  end

  defp stop_prepare(
         %Data{request: {_ref, :prepare, _started}, steps: [%{task: pid} | _rest]} = data
       ), do: Task.Supervisor.terminate_child(data.options.tasks, pid)

  defp stop_prepare(_data), do: :ok

  defp close(data, action, actions \\ []),
    do: {:next_state, :closing, forget(%{data | action: action}), actions}

  defp close_cleared(data), do: %{data | attempts: 0, delay: data.options.timings.wake_retry}

  defp closing_step(data),
    do:
      issue(data, :destroy, fn ->
        WorkbenchProviders.destroy_workbench(Scope.system(), data.provider_id, data.workbench_id)
      end)

  defp retry(data),
    do:
      {:keep_state, %{data | delay: Backoff.next(data.delay)},
       [{:state_timeout, data.delay, :retry}]}

  defp fresh(data),
    do: %{
      data
      | confirmed: 0,
        acks: %{data.acks | sent: 0, timer: nil},
        delay: data.options.timings.wake_retry,
        attempts: 0,
        silences: 0
    }

  defp send_line(data, seq, line),
    do:
      WorkbenchProviders.send_agent_message(
        Scope.system(),
        data.provider_id,
        data.workbench_id,
        seq,
        line
      )

  defp status_of(state, data) do
    %{
      state: state,
      link: data.link,
      ready?: data.link != nil and data.link.ready,
      prompting?: data.link != nil and data.link.prompting
    }
  end

  defp remaining(%{inserted_at: at}, options),
    do: max(options.timings.ready_after - DateTime.diff(DateTime.utc_now(), at, :millisecond), 0)
end
