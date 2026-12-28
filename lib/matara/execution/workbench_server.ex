defmodule Matara.Execution.WorkbenchServer do
  @moduledoc "Looks after the Workbench of one Work Item and the Harness in it: one process, one state machine, from placing the Workbench to destroying it."
  @behaviour :gen_statem

  alias Matara.Access.Scope
  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.Backoff
  alias Matara.Execution.Blockers
  alias Matara.Execution.Harnesses
  alias Matara.Execution.Inference
  alias Matara.Execution.ProviderReplies
  alias Matara.Execution.RetransmissionBuffer
  alias Matara.Execution.ServerEvents
  alias Matara.Execution.Setup
  alias Matara.Execution.SetupDrops
  alias Matara.Execution.Spend
  alias Matara.Execution.Telemetry
  alias Matara.Execution.ToolHandler
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkItemEvents
  alias Matara.Extensions
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Workbench

  require Logger

  @max_setup_drops 3

  defmodule Data do
    @moduledoc false
    @enforce_keys [
      :options,
      :work_item_id,
      :workbench_id,
      :provider_id,
      :offer,
      :harness,
      :settings
    ]
    defstruct [
      :options,
      :work_item_id,
      :workbench_id,
      :provider_id,
      :offer,
      :harness,
      :settings,
      :access_token,
      :deadline,
      :link,
      :instructions,
      :request,
      :action,
      :restart,
      :prompt_span,
      :harness_started_at,
      steps: [],
      delay: 0,
      attempts: 0,
      silences: 0,
      relist?: false,
      mode: :fresh,
      destroyed?: false,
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
    do: :gen_statem.start_link(via(args.options, args.work_item_id), __MODULE__, args, [])

  def via(%TreeConfig{registry: registry}, work_item_id),
    do: {:via, Registry, {registry, work_item_id}}

  def whereis(%TreeConfig{} = options, work_item_id),
    do: GenServer.whereis(via(options, work_item_id))

  def status(options, work_item_id) do
    :gen_statem.call(via(options, work_item_id), :status, 60_000)
  catch
    :exit, _reason -> {:error, :not_running}
  end

  @impl true
  def callback_mode, do: [:handle_event_function, :state_enter]

  @impl true
  def init(args) do
    Process.put(:"$callers", args.options.callers)
    WorkbenchProviders.subscribe_to_workbench_provider(args.provider_id)
    WorkbenchProviders.subscribe_to_workbench_provider_deletion(args.provider_id)
    WorkbenchProviders.subscribe_to_agent(args.provider_id, args.workbench_id)
    Extensions.subscribe_to_faults(args.options.extensions)
    Work.subscribe_work_item(args.work_item_id)
    Harnesses.subscribe(args.work_item_id)

    data = %Data{
      options: args.options,
      work_item_id: args.work_item_id,
      workbench_id: args.workbench_id,
      provider_id: args.provider_id,
      offer: args.offer,
      harness: args.harness,
      settings: args.settings,
      deadline: System.monotonic_time(:millisecond) + remaining(args),
      delay: args.options.timings.wake_retry
    }

    WorkItemEvents.publish(
      args.work_item_id,
      {:server_started, %{workbench_id: args.workbench_id, recovered?: args.resume}}
    )

    {:ok, if(args.resume, do: :listing, else: :issuing_token), data}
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
    case ServerEvents.harness_exited(state, data.link) do
      :restart -> restart(data, :no_stop)
      :close -> close(data, Blockers.harness_exited(code))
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

  def handle_event(:info, {:work_item_changed, _id}, state, data), do: look(state, data)
  def handle_event({:timeout, :look}, :look, state, data), do: look(state, data)

  def handle_event(:info, {:harness_changed, id}, :attached, data) do
    if id == to_string(data.link.harness_id),
      do: harness_changed(data),
      else: :keep_state_and_data
  end

  def handle_event(:info, {:harness_changed, _id}, _state, _data), do: :keep_state_and_data

  def handle_event({:timeout, :flush}, :flush, _state, data), do: {:keep_state, flush(data)}

  def handle_event(:state_timeout, :retry, _state, _data), do: {:repeat_state_and_data, []}

  def handle_event(:state_timeout, :ready_timeout, :awaiting_ready, data) do
    minutes = div(data.options.timings.ready_after, 60_000)

    close(data, Blockers.not_ready(minutes))
  end

  def handle_event(:state_timeout, :go, state, data), do: go(state, data)

  def handle_event(type, content, state, _data) do
    Logger.warning("Unexpected #{inspect(type)} event #{inspect(content)} in #{state}")
    :keep_state_and_data
  end

  defp go(:issuing_token, data) do
    case Workbenches.create_token(data.workbench_id, data.work_item_id) do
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

  defp go(:preparing, data) do
    case need(data) do
      {:close, action} -> close(data, action)
      _open -> load_link(data)
    end
  end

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

  defp go(:starting_harness, %Data{settings: %{"inference" => identifier}} = data)
       when is_binary(identifier) do
    %{tasks: tasks, extensions: connection_manager, timings: timings} = data.options
    params = %{workItemId: data.work_item_id, model: data.settings["model"]}

    issue(data, :inference, fn ->
      task =
        Task.Supervisor.async_nolink(tasks, fn ->
          Inference.get(identifier, params, timings.inference, connection_manager)
        end)

      {:ok, task.ref}
    end)
  end

  defp go(:starting_harness, data), do: start_harness(data, nil)

  defp go(:attaching, data),
    do:
      data
      |> harness_clock()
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
    data = start_pending_tools(data)

    with {:keep_state, data, actions} <- harness_changed(data),
         {:keep_state, data, more} <- look(:attached, data),
         do: {:keep_state, data, actions ++ more}
  end

  defp go(:closing, data), do: closing_step(data)

  defp start_harness(data, inference) do
    data
    |> harness_clock()
    |> issue(:start_agent, fn ->
      WorkbenchProviders.start_agent(
        Scope.system(),
        data.provider_id,
        data.workbench_id,
        data.harness,
        inference
      )
    end)
  end

  defp harness_clock(%Data{harness_started_at: nil} = data),
    do: %{data | harness_started_at: System.monotonic_time()}

  defp harness_clock(data), do: data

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

  defp apply_decision({:start_harness, inference}, _state, _kind, _reply, data),
    do: start_harness(data, inference)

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

  defp apply_decision({:close, blocker}, _state, _kind, _reply, data), do: close(data, blocker)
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

  defp apply_decision(:destroyed, _state, _kind, _reply, data) do
    destroyed(data)
    closing_step(%{data | destroyed?: true})
  end

  defp apply_decision(:ignore, state, kind, reply, _data) do
    Logger.warning("Ignoring a stale #{kind} reply #{inspect(reply)} in #{state}")
    :keep_state_and_data
  end

  defp destroyed(data) do
    with {:ok, workbench} <- delete_workbench(data) do
      Telemetry.emit(
        data,
        [:workbench, :destroyed],
        %{lifetime: Telemetry.since_recorded(workbench.inserted_at)},
        %{by: :worker}
      )

      WorkItemEvents.publish(data.work_item_id, {:workbench_destroyed, data.workbench_id})
    end
  end

  defp delete_workbench(data), do: Workbenches.delete(data.workbench_id, data.options.extensions)

  defp replace(data) do
    delete_workbench(data)
    {:stop, {:shutdown, :workbench_gone}}
  end

  defp rejoined(data, theirs) do
    RetransmissionBuffer.confirm(data.workbench_id, theirs)

    for {seq, line} <- RetransmissionBuffer.list(data.workbench_id, theirs),
        do: send_line(data, seq, line)

    data = data |> fresh() |> from_link() |> harness_started(:rejoin)
    WorkItemEvents.publish(data.work_item_id, :harness_rejoined)
    {:next_state, :attached, data}
  end

  defp from_link(%Data{link: %{prompting: true}} = data), do: start_prompt_span(data)
  defp from_link(data), do: data

  defp harness_started(%Data{harness_started_at: started} = data, mode)
       when is_integer(started) do
    Telemetry.emit(data, [:harness, :started], %{duration: Telemetry.since(started)}, %{
      mode: mode
    })

    %{data | harness_started_at: nil}
  end

  defp harness_started(data, _mode), do: data

  defp start_prompt_span(data) do
    meta = %{harness: data.harness, model: data.settings["model"], prompt: data.link.turns}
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
      %{
        harness: data.harness,
        model: data.settings["model"],
        prompt: span.prompt,
        outcome: if(outcome == :ok, do: :ok, else: :failed),
        cause: cause(outcome)
      }
    )

    %{data | prompt_span: nil}
  end

  defp cause(:ok), do: nil
  defp cause({:failed, cause}), do: cause

  defp restart(data, kind) do
    case Acp.restart_allowed(data.link, System.system_time(:millisecond)) do
      {:error, :too_many_stops} ->
        close(data, Blockers.from_failure(:too_many_stops))

      {:ok, stops} when kind == :no_stop ->
        reset(data, stops ++ [System.system_time(:millisecond)])

      {:ok, stops} ->
        {:next_state, :stopping, %{data | restart: {kind, stops}, attempts: 0}}
    end
  end

  defp reset(data, stops) do
    link = AcpLinks.reset(data.link, stops)

    {:next_state, :starting_harness,
     %{data | link: link, mode: :fresh, attempts: 0, prompt_span: nil, dirty?: false}}
  end

  defp replace_harness(data) do
    restart(%{data | link: AcpLinks.replace(data.link), instructions: nil}, :stop)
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
      WorkItemEvents.publish(data.work_item_id, {:workbench_changed, row})

      if ServerEvents.workbench_changed(state, row.state) == :ready,
        do:
          Telemetry.emit(data, [:workbench, :ready], %{
            duration: Telemetry.since_recorded(row.inserted_at)
          })
    end

    case ServerEvents.workbench_changed(state, workbench.state) do
      :close -> close(data, Blockers.workbench_failed(workbench.message))
      :ready -> {:next_state, :preparing, forget(data)}
      :ignore -> :keep_state_and_data
    end
  end

  defp load_link(data) do
    case AcpLinks.fetch(data.workbench_id) do
      %{client: nil} = link ->
        {:next_state, :starting_harness, %{data | link: link, mode: :fresh}}

      %{} = link ->
        {:next_state, :attaching, %{data | link: link, mode: :rejoin}}

      nil ->
        if Workbenches.setup_started?(data.workbench_id),
          do: close(data, :start_over),
          else: begin_setup(data)
    end
  end

  defp begin_setup(data) do
    workbench = Map.take(data, [:work_item_id, :workbench_id, :harness])

    case Setup.steps(workbench, data.options) do
      {:ok, steps} ->
        Workbenches.update(data.workbench_id, state: :ready, setup_started_at: DateTime.utc_now())
        {:next_state, :setting_up, %{data | steps: steps}}

      :unhealthy ->
        retry(data)

      {:error, :not_found} ->
        close(data, Blockers.setup_unreadable())

      {:error, {:unregistered, identifier}} ->
        close(data, Blockers.extension_unregistered(identifier))

      {:error, {:disabled, identifier}} ->
        close(data, Blockers.extension_disabled(identifier))
    end
  end

  defp extension_dropped(%Data{steps: [%{name: name} | _rest]} = data) do
    case SetupDrops.add(data.options.setup_drops, data.work_item_id) do
      drops when drops < @max_setup_drops -> close(data, :start_over)
      drops -> close(data, Blockers.setup_dropped(name, drops))
    end
  end

  defp set_up(data) do
    SetupDrops.clear(data.options.setup_drops, data.work_item_id)
    link = AcpLinks.insert(data.workbench_id, data.work_item_id)
    {:next_state, :starting_harness, %{data | link: link, mode: :fresh}}
  end

  defp cursor(%Data{mode: :fresh}), do: 0
  defp cursor(%Data{mode: :rejoin, link: link}), do: link.received

  defp client_message(data, seq, text) do
    case Acp.receive_message(data.link, seq, text, context(data)) do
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

  defp context(data), do: Map.take(data, [:settings, :instructions])

  defp apply_step(data, %Acp.Step{link: link, out: out} = step, changes \\ []) do
    case {out, Acp.events(step, DateTime.utc_now())} do
      {[], []} ->
        mark_dirty(%{data | link: link})

      {out, events} ->
        saved = AcpLinks.save(link, out, data.confirmed, events, changes)
        for {seq, line} <- out, do: send_line(data, seq, line)
        {%{data | link: saved, dirty?: false, confirmed: 0}, []}
    end
  end

  defp step_with_effects(data, %Acp.Step{effects: effects} = step) do
    {data, actions} = apply_step(data, step, dropped_prompt(effects))
    run_effects(effects, data, actions)
  end

  defp dropped_prompt(effects),
    do: if(Enum.any?(effects, &match?({:ready, _session}, &1)), do: [prompt: nil], else: [])

  defp mark_dirty(%Data{dirty?: true} = data), do: {data, []}
  defp mark_dirty(data), do: {%{data | dirty?: true}, [{{:timeout, :flush}, @flush_ms, :flush}]}

  defp flush(%Data{dirty?: false} = data), do: data

  defp flush(data) do
    %{data | link: AcpLinks.save(data.link, [], data.confirmed), dirty?: false, confirmed: 0}
  end

  defp run_effects([], data, actions), do: {:keep_state, data, actions}

  defp run_effects([{:failed, :workbench_gone} | _rest], data, _actions), do: replace(data)

  defp run_effects([{:failed, reason} | _rest], data, actions),
    do: close(data, Blockers.from_failure(reason), actions)

  defp run_effects([:resume_refused | _rest], data, _actions), do: replace_harness(data)

  defp run_effects([effect | rest], data, actions) do
    with {:keep_state, data, more} <- perform(effect, data),
         do: run_effects(rest, data, actions ++ more)
  end

  defp perform(:initialized, data), do: look(:attached, data)

  defp perform({:ready, _session}, data), do: {:keep_state, harness_started(data, :fresh), []}

  defp perform({:tool_request, key, request}, data),
    do: {:keep_state, start_tool(data, key, request), []}

  defp perform({:idle, outcome, _text}, data),
    do: data |> stop_prompt_span(outcome) |> harness_changed()

  defp perform({:cost, cost}, data) do
    reported =
      Spend.observe(data.work_item_id, data.settings["model"], data.link.reported_nano, cost)

    if reported == data.link.reported_nano do
      {:keep_state, data, []}
    else
      link = AcpLinks.save(%{data.link | reported_nano: reported}, [], data.confirmed)
      WorkItemEvents.publish(data.work_item_id, {:cost_reported, reported})
      {:keep_state, %{data | link: link, confirmed: 0}, []}
    end
  end

  defp perform(_recorded, data), do: {:keep_state, data, []}

  defp harness_changed(data) do
    {:ok, harness} = Harnesses.fetch(data.link.harness_id)
    data = %{data | instructions: harness.instructions}

    case asked(harness, data) do
      {:ok, step} ->
        {data, actions} = apply_step(data, step, prompt: nil)
        data = if data.link.prompting, do: start_prompt_span(data), else: data
        run_effects(step.effects, data, actions)

      _nothing_to_do ->
        {:keep_state, data, []}
    end
  end

  defp asked(%{instructions: nil}, _data), do: :nothing

  defp asked(%{prompt: nil}, data), do: Acp.start_session(data.link, context(data))

  defp asked(harness, data), do: Acp.prompt(data.link, harness.prompt, harness.instructions)

  defp look(:closing, _data), do: :keep_state_and_data

  defp look(state, data) do
    case need(data) do
      {:close, action} -> close(data, action)
      :worker when state == :attached -> offer_worker(data)
      _nothing -> {:keep_state, data, []}
    end
  end

  defp need(data) do
    case Work.fetch_work_item(data.work_item_id) do
      {:ok, item} -> need_of(item)
      {:error, :not_found} -> {:close, :done}
    end
  end

  defp need_of(item) do
    cond do
      Work.work_item_ended?(item) -> {:close, :done}
      Work.work_item_blocked?(item.id) -> {:close, :blocked}
      item.worker_state == :waiting -> :worker
      true -> :nothing
    end
  end

  defp offer_worker(data) do
    if Acp.initialized?(data.link), do: assign_worker(data), else: {:keep_state, data, []}
  end

  defp assign_worker(data) do
    worker = Scope.worker(data.work_item_id)
    reference = to_string(data.link.harness_id)

    case Work.assign_worker(Scope.system(), data.work_item_id, worker.principal, reference) do
      {:ok, _work_order, _version} ->
        {:keep_state, %{data | delay: data.options.timings.wake_retry}, []}

      {:error, {:rule, _it_ended}} ->
        {:keep_state, data, []}

      {:error, reason} ->
        Logger.warning("Could not assign a Worker to #{data.work_item_id}: #{inspect(reason)}")

        {:keep_state, %{data | delay: Backoff.next(data.delay)},
         [{{:timeout, :look}, data.delay, :look}]}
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
      handler = ToolHandler.handler(data.work_item_id, data.options.mcp_server)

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

  defp closing_step(%Data{destroyed?: false} = data),
    do:
      issue(data, :destroy, fn ->
        WorkbenchProviders.destroy_workbench(Scope.system(), data.provider_id, data.workbench_id)
      end)

  defp closing_step(%Data{action: {:blocker, reason, detail}} = data) do
    scope = %{Scope.system() | principal: Scope.worker(data.work_item_id).principal}
    attrs = %{reason: reason, detail: String.slice(detail, 0, 2_000)}

    case Work.raise_blocker(scope, data.work_item_id, attrs) do
      {:ok, _work_order, _version} ->
        SetupDrops.clear(data.options.setup_drops, data.work_item_id)
        Telemetry.emit(data, [:blocker_raised], %{}, %{reason: reason})
        WorkItemEvents.publish(data.work_item_id, {:blocker_raised, reason})
        {:stop, :normal}

      {:error, {:rule, _message}} ->
        {:stop, :normal}

      {:error, error} ->
        Logger.warning("Could not raise a Blocker on #{data.work_item_id}: #{inspect(error)}")
        retry(data)
    end
  end

  defp closing_step(%Data{action: action}) when action in [:done, :blocked], do: {:stop, :normal}
  defp closing_step(%Data{action: :start_over}), do: {:stop, {:shutdown, :setup_interrupted}}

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
      prompting?: data.link != nil and data.link.prompting,
      reported: data.link && data.link.reported_nano
    }
  end

  defp remaining(%{inserted_at: %DateTime{} = at, options: options}),
    do: max(options.timings.ready_after - DateTime.diff(DateTime.utc_now(), at, :millisecond), 0)

  defp remaining(%{options: options}), do: options.timings.ready_after
end
