defmodule Matara.Execution.WorkbenchLifecycle do
  @moduledoc "The lifecycle of one Work Item's Workbench, from placing it to destroying it."
  @behaviour :gen_statem

  alias Matara.Access.Scope
  alias Matara.Execution.Acp
  alias Matara.Execution.AcpLinks
  alias Matara.Execution.Backoff
  alias Matara.Execution.Blockers
  alias Matara.Execution.MessageStream
  alias Matara.Execution.ProviderReplies
  alias Matara.Execution.Session
  alias Matara.Execution.Setup
  alias Matara.Execution.SetupDrops
  alias Matara.Execution.Spend
  alias Matara.Execution.Telemetry
  alias Matara.Execution.Timekeeping
  alias Matara.Execution.ToolHandler
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Workbench, as: Record
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkbenchTransitions
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemEvents
  alias Matara.Extensions
  alias Matara.Revisions
  alias Matara.Revisions.Station
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Inference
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
      :offer
    ]
    defstruct [
      :options,
      :timesheet,
      :work_item_id,
      :workbench_id,
      :provider_id,
      :offer,
      :harness,
      :settings,
      :inference,
      :access_token,
      :deadline,
      :stream,
      :request,
      :action,
      :turn_span,
      :agent_started_at,
      steps: [],
      delay: 0,
      attempts: 0,
      silences: 0,
      relist?: false,
      destroyed?: false,
      subscribed?: false,
      session: %Session{},
      tools: %{}
    ]
  end

  @save_ms 200

  def child_spec(args),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [args]}, restart: :temporary}

  def start(%TreeConfig{} = options, args) do
    args = Map.put(args, :options, options)
    DynamicSupervisor.start_child(options.workers, child_spec(args))
  end

  def start_link(%{options: options, workbench: workbench} = args),
    do:
      :gen_statem.start_link(
        via(options, to_string(workbench.work_item_id)),
        __MODULE__,
        args,
        []
      )

  def via(%TreeConfig{registry: registry}, work_item_id),
    do: {:via, Registry, {registry, work_item_id}}

  def whereis(%TreeConfig{} = options, work_item_id),
    do: GenServer.whereis(via(options, work_item_id))

  def status(options, work_item_id), do: call(options, work_item_id, :status)

  defp call(options, work_item_id, message) do
    :gen_statem.call(via(options, work_item_id), message, 60_000)
  catch
    :exit, _reason -> {:error, :not_running}
  end

  @impl true
  def callback_mode, do: [:handle_event_function, :state_enter]

  @impl true
  def init(%{options: options, workbench: %Record{} = workbench, resume: resume?}) do
    Process.put(:"$callers", options.callers)
    workbench_id = to_string(workbench.id)
    work_item_id = to_string(workbench.work_item_id)
    WorkbenchProviders.subscribe_to_workbench_provider(workbench.provider_id)
    WorkbenchProviders.subscribe_to_workbench_provider_deletion(workbench.provider_id)
    WorkbenchProviders.subscribe_to_agent(workbench.provider_id, workbench_id)
    Extensions.subscribe_to_faults(options.extensions)

    data = %Data{
      options: options,
      work_item_id: work_item_id,
      workbench_id: workbench_id,
      provider_id: workbench.provider_id,
      offer: workbench.offer,
      deadline: System.monotonic_time(:millisecond) + remaining(workbench, options),
      delay: options.timings.wake_retry
    }

    WorkItemEvents.publish(
      work_item_id,
      {:worker_started, %{workbench_id: workbench_id, recovered?: resume?}}
    )

    {:ok, if(resume?, do: :listing, else: :assigning), data}
  end

  @impl true
  def handle_event(:enter, old, :closing, data) when old != :closing do
    end_open_turn(data.timesheet)
    {:keep_state, close_cleared(data), [{:state_timeout, 0, :go}]}
  end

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
    case WorkbenchTransitions.agent_exited(state) do
      :close -> close(data, Blockers.agent_exited(code))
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
        _state,
        %Data{workbench_id: id}
      ), do: :keep_state_and_data

  def handle_event(
        :info,
        {:workbench_provider, _id, {:messages_ack, id, last_received}},
        :attached,
        %Data{workbench_id: id} = data
      ) do
    {data, actions} = put_stream(data, MessageStream.confirm(data.stream, last_received))
    {:keep_state, data, actions}
  end

  def handle_event(
        :info,
        {:workbench_provider, _id, {:messages_ack, id, _last_received}},
        _state,
        %Data{workbench_id: id}
      ), do: :keep_state_and_data

  def handle_event(:info, :ack_due, :attached, data),
    do: {:keep_state, %{data | stream: MessageStream.acknowledge(data.stream)}}

  def handle_event(:info, :ack_due, _state, _data), do: :keep_state_and_data

  def handle_event(:info, {:work_item_inbox, _id}, :attached, data),
    do: data |> forget_nudges() |> decide()

  def handle_event(:info, {:work_item_ended, _id}, state, data) do
    case WorkbenchTransitions.work_item_ended(state) do
      :close -> close(data, :done)
      :ignore -> :keep_state_and_data
    end
  end

  def handle_event(:info, {:work_item_inbox, _id}, _state, data),
    do: {:keep_state, forget_nudges(data)}

  def handle_event({:timeout, :poll}, next_move, :attached, data), do: decide(data, next_move)
  def handle_event({:timeout, :poll}, _next_move, _state, _data), do: :keep_state_and_data

  def handle_event(
        {:timeout, :retry_turn},
        :retry_turn,
        :attached,
        %Data{session: session} = data
      ), do: send_prompt(%{data | session: Session.without_retry(session)}, session.retry)

  def handle_event({:timeout, :retry_turn}, :retry_turn, _state, _data), do: :keep_state_and_data

  def handle_event({:timeout, :save}, :save, _state, data),
    do: {:keep_state, %{data | stream: MessageStream.save(data.stream)}}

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

  defp go(:assigning, data) do
    with :ok <- WorkerScope.assign(data.work_item_id),
         {:ok, token} <- Workbenches.create_token(data.workbench_id, data.work_item_id) do
      {:next_state, :creating, fresh(%{data | access_token: token})}
    else
      {:error, :not_found} -> retry(data)
      {:error, reason} -> {:stop, {:shutdown, {:cannot_assign, reason}}}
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
    case ensure_subscribed(data) do
      {:ok, data} ->
        if ended?(data) or Work.work_item_blocked?(data.work_item_id),
          do: close(data, :done),
          else: prepare(data)

      {:error, _reason} ->
        retry(data)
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
        Extensions.prepare_workbench(identifier, params, connection_manager)
      end)

    data = %{data | steps: [%{step | task: task.pid} | rest]}

    issue(data, :prepare, fn -> {:ok, task.ref} end)
  end

  defp go(:starting_agent, %Data{inference: identifier} = data) when is_binary(identifier) do
    %{tasks: tasks, extensions: connection_manager, timings: timings} = data.options
    work_item_id = data.work_item_id
    model = data.settings["model"]

    issue(data, :inference, fn ->
      task =
        Task.Supervisor.async_nolink(tasks, fn ->
          with {:ok, attrs} <-
                 Extensions.get_inference(
                   identifier,
                   work_item_id,
                   model,
                   timings.inference,
                   connection_manager
                 ),
               do: {:ok, struct!(Inference, attrs)}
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
          data.stream.link.received
        )
      end)

  defp go(:stopping, data),
    do:
      issue(data, :stop_agent, fn ->
        WorkbenchProviders.stop_agent(Scope.system(), data.provider_id, data.workbench_id)
      end)

  defp go(:attached, data), do: data |> start_pending_tools() |> decide()

  defp go(:closing, data), do: closing_step(data)

  defp start_agent(data, inference) do
    data
    |> agent_clock()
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
    case ProviderReplies.silence(kind, reply_context(data)) do
      :ask_again ->
        Logger.warning(
          "Workbench Provider #{data.provider_id} did not answer #{kind} for #{data.workbench_id}; asking again"
        )

        retry(data)

      decision ->
        apply_decision(decision, data)
    end
  end

  defp reply(state, kind, reply, data) do
    case ProviderReplies.reply(state, kind, reply, reply_context(data)) do
      :ignore ->
        Logger.warning("Ignoring a stale #{kind} reply #{inspect(reply)} in #{state}")
        :keep_state_and_data

      decision ->
        apply_decision(decision, data)
    end
  end

  defp reply_context(data) do
    %{
      workbench_id: data.workbench_id,
      mode: mode(data),
      attempts: data.attempts,
      silences: data.silences,
      relist?: data.relist?,
      step: step_name(data)
    }
  end

  defp mode(%Data{stream: %{link: %{client: %{}}}}), do: :rejoin
  defp mode(_data), do: :fresh

  defp step_name(%Data{steps: [%{name: name} | _rest]}), do: name
  defp step_name(_data), do: nil

  defp apply_decision({:next, :preparing, changes}, data),
    do: {:next_state, :preparing, data |> struct!(changes) |> fresh()}

  defp apply_decision({:next, next, changes}, data),
    do: {:next_state, next, struct!(data, changes)}

  defp apply_decision({:retry, changes}, data), do: retry(struct!(data, changes))

  defp apply_decision({:start_agent, inference}, data), do: start_agent(data, inference)

  defp apply_decision({:retry_destroy, reason}, data) do
    Logger.warning("Could not destroy Workbench #{data.workbench_id}: #{inspect(reason)}")
    retry(data)
  end

  defp apply_decision(:step_done, %Data{steps: [_done]} = data), do: set_up(%{data | steps: []})

  defp apply_decision(:step_done, %Data{steps: [_done | rest]} = data),
    do: {:repeat_state, %{data | steps: rest}}

  defp apply_decision(:start_over, data), do: close(data, :start_over)

  defp apply_decision(:extension_dropped, data), do: extension_dropped(data)

  defp apply_decision({:close, blocker}, data), do: close(data, blocker)
  defp apply_decision(:replace, data), do: replace(data)

  defp apply_decision(:begin_handshake, data) do
    {data, actions} = apply_step(data, Acp.begin(data.stream.link))
    {:next_state, :attached, %{data | attempts: 0}, actions}
  end

  defp apply_decision({:rejoin, theirs}, data), do: rejoined(data, theirs)
  defp apply_decision({:restart, kind}, data), do: restart(data, kind)

  defp apply_decision(:stopped, data), do: reset(data)

  defp apply_decision(:destroyed, data) do
    with {:ok, workbench} <- delete_workbench(data),
         do: Telemetry.workbench_destroyed(workbench)

    closing_step(%{data | destroyed?: true})
  end

  defp delete_workbench(data), do: Workbenches.delete(data.workbench_id, data.options.extensions)

  defp replace(data) do
    delete_workbench(data)
    {:stop, {:shutdown, :workbench_gone}}
  end

  defp rejoined(data, theirs) do
    data = %{
      data
      | stream: MessageStream.resend(data.stream, theirs),
        session: Session.without_retry(data.session)
    }

    data = data |> fresh() |> running_turn() |> agent_started(:rejoin)
    WorkItemEvents.publish(data.work_item_id, :agent_rejoined)
    {:next_state, :attached, data, [{{:timeout, :retry_turn}, :cancel}]}
  end

  defp running_turn(%Data{stream: %{link: %{last_turn: :running}}} = data),
    do: start_turn_span(data, data.stream.link.turns)

  defp running_turn(data), do: data

  defp agent_started(%Data{agent_started_at: started} = data, mode) when is_integer(started) do
    Telemetry.emit(data, [:agent, :started], %{duration: Telemetry.since(started)}, %{mode: mode})
    %{data | agent_started_at: nil}
  end

  defp agent_started(data, _mode), do: data

  defp start_turn_span(data, turn) do
    meta = %{harness: data.harness, model: data.settings["model"], turn: turn}
    Telemetry.emit(data, [:turn, :start], %{system_time: System.system_time()}, meta)

    %{
      data
      | turn_span: %{
          started: System.monotonic_time(),
          reported: data.stream.link.reported_nano,
          turn: turn
        }
    }
  end

  defp cause(:ok), do: nil
  defp cause({:failed, cause}), do: cause

  defp stop_turn_span(%Data{turn_span: nil} = data, _outcome), do: data

  defp stop_turn_span(%Data{turn_span: span} = data, outcome) do
    Telemetry.emit(
      data,
      [:turn, :stop],
      %{
        duration: Telemetry.since(span.started),
        cost_nano: data.stream.link.reported_nano - span.reported
      },
      %{
        harness: data.harness,
        model: data.settings["model"],
        turn: span.turn,
        outcome: if(outcome == :ok, do: :ok, else: :failed),
        cause: cause(outcome)
      }
    )

    %{data | turn_span: nil}
  end

  defp restart(data, kind) do
    Timekeeping.turn_ended(data.timesheet)

    cond do
      not Acp.restart_allowed?(data.stream.link, System.system_time(:millisecond)) ->
        close(data, Blockers.from_failure(:too_many_stops))

      kind == :no_stop ->
        reset(data)

      true ->
        {:next_state, :stopping, %{data | attempts: 0}}
    end
  end

  defp reset(data) do
    link = Acp.restarted(data.stream.link, System.system_time(:millisecond))

    {:next_state, :starting_agent,
     %{
       data
       | stream: MessageStream.reset(data.stream, link),
         attempts: 0,
         session: Session.restarted(data.session)
     }, [{{:timeout, :retry_turn}, :cancel}]}
  end

  defp connected(state, data) do
    case WorkbenchTransitions.connected(state, data.request) do
      :ask_again -> {:repeat_state, data, [{:state_timeout, :cancel}]}
      :ignore -> :keep_state_and_data
      :start_over -> close(data, :start_over)
      {:next, :listing} -> {:next_state, :listing, data}
      {:next, :attaching} -> {:next_state, :attaching, data}
    end
  end

  defp workbench_changed(state, %Workbench{} = workbench, data) do
    transition = WorkbenchTransitions.workbench_changed(state, workbench.state)

    recorded =
      Workbenches.update(workbench.id,
        state: workbench.state,
        reference: workbench.reference,
        message: workbench.message
      )

    with {:ok, row} <- recorded do
      WorkItemEvents.publish(data.work_item_id, {:workbench_changed, row})

      if transition == :ready,
        do:
          Telemetry.emit(data, [:workbench, :ready], %{
            duration: Telemetry.since_recorded(row.inserted_at)
          })
    end

    case transition do
      :close -> close(data, Blockers.workbench_failed(workbench.message))
      :ready -> {:next_state, :preparing, forget(data)}
      :ignore -> :keep_state_and_data
    end
  end

  defp prepare(data) do
    with {:ok, data} <- ensure_station(data),
         {:ok, data} <- ensure_system(data) do
      load_link(data)
    else
      {:error, _reason} -> retry(data)
    end
  end

  defp ensure_station(%Data{harness: harness} = data) when is_binary(harness), do: {:ok, data}

  defp ensure_station(data) do
    with {:ok, item} <- Work.fetch_work_item(data.work_item_id),
         {:ok, station} <- Revisions.fetch_station(Scope.system(), item.station_id),
         {:ok, timesheet} <- Timekeeping.fetch_or_create_timesheet(item) do
      {inference, settings} = station |> Station.harness_settings() |> Map.pop("inference")
      harness = Station.harness_name(station)

      {:ok,
       %{
         data
         | timesheet: timesheet,
           harness: harness,
           settings: settings,
           inference: inference
       }}
    end
  end

  defp ensure_system(%Data{session: %{system: system}} = data) when is_binary(system),
    do: {:ok, data}

  defp ensure_system(data) do
    with {:ok, view} <- worker_view(data), do: {:ok, %{data | session: Session.new(view)}}
  end

  defp worker_view(data),
    do: Work.fetch_worker_view(WorkerScope.scope(data.work_item_id), data.work_item_id)

  defp ensure_subscribed(%Data{subscribed?: true} = data), do: {:ok, data}

  defp ensure_subscribed(data) do
    with :ok <- Work.subscribe_inbox(WorkerScope.scope(data.work_item_id), data.work_item_id),
         :ok <- Work.subscribe_work_item_ended(data.work_item_id) do
      {:ok, %{data | subscribed?: true}}
    end
  end

  defp ended?(data) do
    scope = WorkerScope.scope(data.work_item_id)

    item_ended?(data.work_item_id) or
      match?({:ok, %{ended: true}}, Work.fetch_worker_wake(scope, data.work_item_id))
  end

  defp item_ended?(work_item_id) do
    case Work.fetch_work_item(work_item_id) do
      {:ok, item} -> Work.work_item_ended?(item)
      {:error, :not_found} -> false
    end
  end

  defp load_link(data) do
    case AcpLinks.fetch(data.workbench_id) do
      %{client: nil} = link ->
        {:next_state, :starting_agent, open_stream(data, link)}

      %{} = link ->
        {:next_state, :attaching, open_stream(data, link)}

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
    {:next_state, :starting_agent, open_stream(data, link)}
  end

  defp client_message(data, seq, text) do
    context = %{settings: data.settings, system: data.session.system}

    case MessageStream.accept(data.stream, seq) do
      :duplicate ->
        :keep_state_and_data

      :gap ->
        {:next_state, :attaching, data}

      {:ok, stream} ->
        step = Acp.receive_message(stream.link, text, context)
        {data, actions} = apply_step(%{data | stream: stream}, step)
        run_effects(step.effects, data, actions)
    end
  end

  defp open_stream(data, link) do
    stream = %MessageStream{
      provider_id: data.provider_id,
      workbench_id: data.workbench_id,
      link: link,
      ack_interval: data.options.timings.ack
    }

    %{data | stream: stream}
  end

  defp apply_step(data, %Acp.Step{link: link, out: []}),
    do: put_stream(data, MessageStream.put_link(data.stream, link))

  defp apply_step(data, %Acp.Step{link: link, out: lines}),
    do: put_stream(data, MessageStream.send_messages(data.stream, link, lines))

  defp put_stream(%Data{stream: %{unsaved?: false}} = data, %{unsaved?: true} = stream),
    do: {%{data | stream: stream}, [{{:timeout, :save}, @save_ms, :save}]}

  defp put_stream(data, stream), do: {%{data | stream: stream}, []}

  defp run_effects(effects, data, actions) do
    Enum.reduce_while(effects, {:keep_state, data, actions}, fn effect, {_kept, data, actions} ->
      case perform(effect, data, actions) do
        {:keep_state, _data, _actions} = kept -> {:cont, kept}
        transition -> {:halt, transition}
      end
    end)
  end

  defp perform(:ready, data, actions) do
    WorkItemEvents.publish(
      data.work_item_id,
      {:agent_started, %{restarted?: data.stream.link.generation > 0}}
    )

    continue(decide(agent_started(data, :fresh)), actions)
  end

  defp perform(:unprompted_started, data, actions) do
    Timekeeping.turn_started(data.timesheet)
    {:keep_state, data, actions}
  end

  defp perform(:unprompted_ended, data, actions) do
    Timekeeping.turn_ended(data.timesheet)
    {:keep_state, data, actions}
  end

  defp perform({:tool_request, key, request}, data, actions),
    do: {:keep_state, start_tool(data, key, request), actions}

  defp perform({:cost, cost}, data, actions) do
    reported =
      Spend.observe(
        data.work_item_id,
        data.settings["model"],
        data.stream.link.reported_nano,
        cost
      )

    if reported == data.stream.link.reported_nano do
      {:keep_state, data, actions}
    else
      link = %{data.stream.link | reported_nano: reported}
      stream = data.stream |> MessageStream.put_link(link) |> MessageStream.save()
      WorkItemEvents.publish(data.work_item_id, {:cost_reported, reported})
      {:keep_state, %{data | stream: stream}, actions}
    end
  end

  defp perform({:turn_ended, outcome}, data, actions) do
    Timekeeping.turn_ended(data.timesheet)
    WorkItemEvents.publish(data.work_item_id, {:turn_ended, outcome})
    continue(turn_ended(stop_turn_span(data, outcome), outcome), actions)
  end

  defp perform({:failed, reason}, data, actions),
    do: close(data, Blockers.from_failure(reason), actions)

  defp continue({:keep_state, data, more}, actions), do: {:keep_state, data, actions ++ more}

  defp continue({:next_state, state, data, more}, actions),
    do: {:next_state, state, data, actions ++ more}

  defp turn_ended(data, :ok), do: decide(%{data | session: Session.turn_ended(data.session, :ok)})

  defp turn_ended(data, {:failed, _cause} = failed) do
    case Session.turn_ended(data.session, failed) do
      {:retry, session} ->
        {:keep_state, %{data | session: session},
         [
           {{:timeout, :retry_turn}, data.options.timings.turn_retry * session.retries,
            :retry_turn}
         ]}

      {:give_up, blocker} ->
        close(data, blocker)
    end
  end

  defp forget_nudges(data), do: %{data | session: Session.forget_nudges(data.session)}

  defp decide(data, next_move \\ nil) do
    facts = session_facts(data)

    if Session.idle?(data.session, facts),
      do: decide_idle(data, facts, next_move),
      else: {:keep_state, data, []}
  end

  defp session_facts(%Data{stream: %{link: link}}),
    do: %{
      ready?: link.ready,
      first_prompt?: link.turns == 0,
      last_turn: link.last_turn,
      system_in_prompt?: link.system_in_prompt,
      background: idle_background(link.client)
    }

  defp idle_background(%{state: :idle, background: background}), do: background
  defp idle_background(_client), do: nil

  defp decide_idle(data, facts, next_move) do
    case Work.fetch_worker_wake(WorkerScope.scope(data.work_item_id), data.work_item_id) do
      {:ok, wake} -> next_turn(read_ok(data), facts, wake, next_move)
      {:error, _reason} -> read_failed(data)
    end
  end

  defp next_turn(data, facts, wake, next_move) do
    case first_prompt_view(data, facts) do
      {:ok, view} ->
        carry_out(data, Session.next_turn(data.session, facts, wake, view), next_move)

      {:error, _reason} ->
        read_failed(data)
    end
  end

  defp first_prompt_view(data, %{first_prompt?: true}), do: worker_view(data)
  defp first_prompt_view(_data, _facts), do: {:ok, nil}

  defp carry_out(data, :done, _next_move), do: close(data, :done)
  defp carry_out(data, :wait, _next_move), do: {:keep_state, data, [poll_action(data)]}
  defp carry_out(data, {:prompt, prompt}, _next_move), do: send_prompt(data, prompt)

  defp carry_out(data, {:nudge, move, prompt}, move),
    do: send_prompt(%{data | session: Session.nudged(data.session, move)}, prompt)

  defp carry_out(data, {:nudge, move, _prompt}, _next_move),
    do: {:keep_state, data, [poll_action(data, move)]}

  defp read_ok(data), do: %{data | delay: data.options.timings.wake_retry}

  defp read_failed(data) do
    {:keep_state, %{data | delay: Backoff.next(data.delay)},
     [{{:timeout, :poll}, data.delay, nil}]}
  end

  defp start_turn(data, turn) do
    Timekeeping.turn_started(data.timesheet)
    WorkItemEvents.publish(data.work_item_id, {:turn_started, %{turn: turn}})
    start_turn_span(data, turn)
  end

  defp send_prompt(data, prompt) do
    case Acp.prompt(data.stream.link, prompt) do
      {:ok, step} ->
        {data, actions} = apply_step(data, step)
        {:keep_state, start_turn(data, step.link.turns), actions}

      {:error, :busy} ->
        {:keep_state, data, [poll_action(data)]}

      {:error, :too_large} ->
        close(data, Blockers.message_too_large())
    end
  end

  defp poll_action(data, next_move \\ nil),
    do: {{:timeout, :poll}, data.options.timings.poll, next_move}

  defp start_pending_tools(data) do
    Enum.reduce(Acp.pending_tools(data.stream.link), data, fn {key, request}, data ->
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
    case Acp.answer(data.stream.link, key, reply) do
      {:ok, step} ->
        {data, actions} = apply_step(data, step)
        {:keep_state, data, actions}

      {:error, :unknown_request} ->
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

  defp end_open_turn(nil), do: :ok
  defp end_open_turn(timesheet), do: Timekeeping.turn_ended(timesheet)

  defp close_cleared(data), do: %{data | attempts: 0, delay: data.options.timings.wake_retry}

  defp closing_step(%Data{destroyed?: false} = data),
    do:
      issue(data, :destroy, fn ->
        WorkbenchProviders.destroy_workbench(Scope.system(), data.provider_id, data.workbench_id)
      end)

  defp closing_step(%Data{action: {:blocker, reason, detail}} = data) do
    case WorkerScope.raise_blocker(data.work_item_id, reason, detail) do
      :ok ->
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

  defp closing_step(%Data{action: :done}), do: {:stop, :normal}
  defp closing_step(%Data{action: :start_over}), do: {:stop, {:shutdown, :setup_interrupted}}

  defp retry(data),
    do:
      {:keep_state, %{data | delay: Backoff.next(data.delay)},
       [{:state_timeout, data.delay, :retry}]}

  defp fresh(data), do: %{data | delay: data.options.timings.wake_retry, attempts: 0, silences: 0}

  defp status_of(state, data) do
    link = data.stream && data.stream.link

    %{
      state: state,
      ready?: link != nil and link.ready,
      last_turn: link && link.last_turn,
      retries: data.session.retries
    }
  end

  defp remaining(%Record{inserted_at: at}, options),
    do: max(options.timings.ready_after - DateTime.diff(DateTime.utc_now(), at, :millisecond), 0)
end
