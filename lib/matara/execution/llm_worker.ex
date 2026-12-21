defmodule Matara.Execution.LlmWorker do
  @moduledoc "The Worker of one Work Item that does its work through an agent on a Workbench: one process, one state machine, from placing the Workbench to destroying it."
  @behaviour :gen_statem

  alias Matara.Access.Scope
  alias Matara.Execution.Acp
  alias Matara.Execution.Conversations
  alias Matara.Execution.Options
  alias Matara.Execution.Prompts
  alias Matara.Execution.ProviderErrors
  alias Matara.Execution.Spend
  alias Matara.Execution.Telemetry
  alias Matara.Execution.ToolHandler
  alias Matara.Execution.Turns
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Execution.WorkItemEvents
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Workbench

  require Logger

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
      :deadline,
      :record,
      :system,
      :request,
      :action,
      :restart,
      :inserted_at,
      :request_started,
      :turn_span,
      :agent_started_at,
      delay: 0,
      attempts: 0,
      silences: 0,
      relist?: false,
      mode: :fresh,
      blocker_raised?: false,
      destroyed?: false,
      subscribed?: false,
      dirty?: false,
      turn: :idle,
      retries: 0,
      tools: %{}
    ]
  end

  @max_delay to_timeout(second: 30)
  @max_silences 3
  @flush_ms 200
  @creating_states [:creating, :listing, :awaiting_ready]
  @exit_states [:attaching, :conversing]
  @request_states [:creating, :listing, :starting_agent, :attaching, :stopping, :closing]

  def child_spec(args),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [args]}, restart: :temporary}

  def start(%Options{} = options, args) do
    args = Map.put(args, :options, options)
    DynamicSupervisor.start_child(options.workers, child_spec(args))
  end

  def start_link(args),
    do: :gen_statem.start_link(via(args.options, args.work_item_id), __MODULE__, args, [])

  def via(%Options{registry: registry}, work_item_id),
    do: {:via, Registry, {registry, work_item_id}}

  def whereis(%Options{} = options, work_item_id),
    do: GenServer.whereis(via(options, work_item_id))

  def status(options, work_item_id), do: call(options, work_item_id, :status)
  def prompt(options, work_item_id, text), do: call(options, work_item_id, {:prompt, text})

  defp call(options, work_item_id, message) do
    :gen_statem.call(via(options, work_item_id), message, 60_000)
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

    data = %Data{
      options: args.options,
      work_item_id: args.work_item_id,
      workbench_id: args.workbench_id,
      provider_id: args.provider_id,
      offer: args.offer,
      harness: args.harness,
      settings: args.settings,
      deadline: System.monotonic_time(:millisecond) + remaining(args),
      inserted_at: Map.get(args, :inserted_at),
      delay: args.options.timings.wake_retry
    }

    WorkItemEvents.publish(
      args.work_item_id,
      {:worker_started, %{workbench_id: args.workbench_id, recovered?: args.resume}}
    )

    {:ok, if(args.resume, do: :listing, else: :assigning), data}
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

  def handle_event({:call, from}, {:prompt, text}, :conversing, data) do
    case Acp.prompt(data.record, text, false) do
      {:ok, step} ->
        {data, actions} = apply_step(data, step)

        {:keep_state, start_turn(%{data | turn: :prompting}, false),
         [{:reply, from, :ok} | actions]}

      {:error, reason} ->
        {:keep_state_and_data, [{:reply, from, {:error, reason}}]}
    end
  end

  def handle_event({:call, from}, {:prompt, _text}, state, _data) when state != :conversing,
    do: {:keep_state_and_data, [{:reply, from, {:error, :not_running}}]}

  def handle_event(:internal, {:reply, kind, reply}, state, data),
    do: reply(state, kind, reply, data)

  def handle_event(:info, {ref, reply}, _state, %Data{request: {ref, kind}} = data) do
    Process.demonitor(ref, [:flush])
    answered(data, kind, reply)
  end

  def handle_event(
        :info,
        {:DOWN, ref, :process, _pid, _reason},
        _state,
        %Data{request: {ref, kind}} = data
      ), do: answered(data, kind, {:error, :not_connected})

  def handle_event(:state_timeout, :no_answer, _state, %Data{request: {ref, kind}} = data) do
    Process.demonitor(ref, [:flush])
    request_finished(data, kind, :no_answer)
    no_answer(%{data | request: nil}, kind)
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
    Workbenches.delete(data.workbench_id)
    {:stop, {:shutdown, :provider_deleted}}
  end

  def handle_event(:info, {:workbench_provider, _id, :connected}, state, data),
    do: connected(state, data)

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
      )
      when state in @exit_states, do: close(data, agent_exited(code))

  def handle_event(:info, {:workbench_provider, _id, {:agent_exited, id, _code}}, state, %Data{
        workbench_id: id
      })
      when state not in @exit_states, do: :keep_state_and_data

  def handle_event(
        :info,
        {:workbench_provider, _id, {:client_message, id, seq, text}},
        :conversing,
        %Data{workbench_id: id} = data
      ), do: client_message(data, seq, text)

  def handle_event(
        :info,
        {:workbench_provider, _id, {:client_message, id, _seq, _text}},
        state,
        %Data{workbench_id: id}
      )
      when state != :conversing, do: :keep_state_and_data

  def handle_event(:info, {:work_item_inbox, _id}, :conversing, data), do: decide(data)
  def handle_event(:info, {:work_item_ended, _id}, :closing, _data), do: :keep_state_and_data
  def handle_event(:info, {:work_item_ended, _id}, _state, data), do: close(data, :done)

  def handle_event(:info, {:work_item_inbox, _id}, state, _data) when state != :conversing,
    do: :keep_state_and_data

  def handle_event({:timeout, :poll}, :poll, :conversing, data), do: decide(data)
  def handle_event({:timeout, :poll}, :poll, _state, _data), do: :keep_state_and_data

  def handle_event({:timeout, :retry_turn}, text, :conversing, data),
    do: send_prompt(%{data | turn: :idle}, text)

  def handle_event({:timeout, :retry_turn}, _text, _state, _data), do: :keep_state_and_data

  def handle_event({:timeout, :flush}, :flush, _state, data), do: {:keep_state, flush(data)}

  def handle_event(:state_timeout, :retry, _state, _data), do: {:repeat_state_and_data, []}

  def handle_event(:state_timeout, :ready_timeout, :awaiting_ready, data) do
    minutes = div(data.options.timings.ready_after, 60_000)

    close(
      data,
      {:blocker, "workbench_failed", "The Workbench was not ready after #{minutes} minutes."}
    )
  end

  def handle_event(:state_timeout, :go, state, data), do: go(state, data)

  def handle_event(type, content, state, _data) do
    Logger.warning("Unexpected #{inspect(type)} event #{inspect(content)} in #{state}")
    :keep_state_and_data
  end

  defp go(:assigning, data) do
    case WorkerScope.assign(data.work_item_id) do
      :ok -> {:next_state, :creating, fresh(data)}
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
          data.offer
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
    with {:ok, data} <- ensure_system(data),
         {:ok, data} <- ensure_subscribed(data) do
      case Work.fetch_worker_wake(WorkerScope.scope(data.work_item_id), data.work_item_id) do
        {:ok, %{ended: true}} -> close(data, :done)
        _other -> load_record(data)
      end
    else
      {:error, _reason} -> retry(data)
    end
  end

  defp go(:starting_agent, data),
    do:
      data
      |> agent_clock()
      |> issue(:start_agent, fn ->
        WorkbenchProviders.start_agent(
          Scope.system(),
          data.provider_id,
          data.workbench_id,
          data.harness
        )
      end)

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

  defp go(:conversing, data) do
    {data, actions} = start_pending_tools(data)

    case decide(data) do
      {:keep_state, data, more} -> {:keep_state, data, actions ++ more}
      other -> other
    end
  end

  defp go(:closing, data), do: closing_step(data)

  defp agent_clock(%Data{agent_started_at: nil} = data),
    do: %{data | agent_started_at: System.monotonic_time()}

  defp agent_clock(data), do: data

  defp issue(data, kind, ask) do
    case ask.() do
      {:ok, ref} ->
        {:keep_state, %{data | request: {ref, kind}, request_started: System.monotonic_time()},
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

  defp request_finished(data, kind, result) do
    Telemetry.emit(
      data,
      [:provider_request, :stop],
      %{duration: Telemetry.since(data.request_started)},
      %{
        kind: kind,
        result: result
      }
    )
  end

  defp no_answer(data, :destroy), do: retry(data)

  defp no_answer(%Data{silences: silences} = data, :create) when silences + 1 >= @max_silences do
    close(
      data,
      {:blocker, "workbench_failed", "The Workbench Provider did not answer create."}
    )
  end

  defp no_answer(data, :create), do: retry(%{data | silences: data.silences + 1, relist?: true})

  defp no_answer(data, kind) do
    Logger.warning(
      "Workbench Provider #{data.provider_id} did not answer #{kind} for #{data.workbench_id}; asking again"
    )

    retry(data)
  end

  defp reply(:creating, :create, :ok, %Data{relist?: true} = data),
    do: {:next_state, :listing, %{data | relist?: false}}

  defp reply(:creating, :create, :ok, data), do: {:next_state, :awaiting_ready, data}
  defp reply(:creating, :create, {:error, reason}, data), do: create_failed(data, reason)

  defp reply(:listing, :list, {:ok, listed}, data),
    do: listed(Enum.find(listed, &(&1.id == data.workbench_id)), data)

  defp reply(:listing, :list, {:error, reason}, data), do: problem(data, reason)

  defp reply(:starting_agent, :start_agent, :ok, data),
    do: {:next_state, :attaching, %{data | mode: :fresh, attempts: 0}}

  defp reply(:starting_agent, :start_agent, {:error, reason}, data), do: problem(data, reason)

  defp reply(:attaching, :attach, {:ok, theirs}, data), do: attached(data, theirs)
  defp reply(:attaching, :attach, {:error, reason}, data), do: attach_problem(data, reason)

  defp reply(:stopping, :stop_agent, :ok, data) do
    drop_client_messages(data.workbench_id)
    stops = elem(data.restart, 1) ++ [System.system_time(:millisecond)]
    reset(data, stops)
  end

  defp reply(:stopping, :stop_agent, {:error, reason}, data), do: problem(data, reason)

  defp reply(:closing, :destroy, :ok, data) do
    destroyed(data)
    closing_step(%{data | destroyed?: true})
  end

  defp reply(:closing, :destroy, {:error, reason}, data) do
    case ProviderErrors.classify(reason) do
      {:fatal, :workbench_gone} ->
        reply(:closing, :destroy, :ok, data)

      _other ->
        Logger.warning("Could not destroy Workbench #{data.workbench_id}: #{inspect(reason)}")
        retry(data)
    end
  end

  defp reply(state, kind, reply, _data) do
    Logger.warning("Ignoring a stale #{kind} reply #{inspect(reply)} in #{state}")
    :keep_state_and_data
  end

  defp destroyed(data) do
    with {:ok, workbench} <- Workbenches.delete(data.workbench_id) do
      Telemetry.emit(
        data,
        [:workbench, :destroyed],
        %{lifetime: Telemetry.since_recorded(workbench.inserted_at)},
        %{by: :worker}
      )

      WorkItemEvents.publish(data.work_item_id, {:workbench_destroyed, data.workbench_id})
    end
  end

  defp create_failed(data, reason) do
    case ProviderErrors.classify(reason) do
      :connection ->
        retry(%{data | relist?: true})

      _answer ->
        close(
          data,
          {:blocker, "workbench_failed", "The Workbench could not be created: #{inspect(reason)}"}
        )
    end
  end

  defp listed(nil, data) do
    Workbenches.delete(data.workbench_id)
    {:stop, {:shutdown, :workbench_gone}}
  end

  defp listed(%Workbench{state: :ready}, data), do: {:next_state, :preparing, fresh(data)}
  defp listed(%Workbench{state: :creating}, data), do: {:next_state, :awaiting_ready, data}

  defp listed(%Workbench{state: :failed} = workbench, data),
    do: close(data, workbench_failed(workbench))

  defp problem(data, reason) do
    case ProviderErrors.classify(reason) do
      :connection -> retry(data)
      {:fatal, :workbench_gone} -> replace(data)
      {:fatal, failure} -> close(data, failure(failure))
      _answer -> refused(data, reason)
    end
  end

  defp attach_problem(data, reason) do
    case ProviderErrors.classify(reason) do
      :unknown_agent -> restart(data, :no_stop)
      :gone -> restart(data, :stop)
      _other -> problem(data, reason)
    end
  end

  defp refused(data, reason) do
    case ProviderErrors.refusal(data.attempts) do
      :give_up -> close(data, failure({:provider_refused, reason}))
      :retry -> retry(%{data | attempts: data.attempts + 1})
    end
  end

  defp replace(data) do
    Workbenches.delete(data.workbench_id)
    {:stop, {:shutdown, :workbench_gone}}
  end

  defp attached(%Data{mode: :fresh, record: record} = data, 0) do
    {data, actions} = apply_step(data, Acp.begin(record))
    {:next_state, :conversing, %{data | mode: :rejoin, attempts: 0}, actions}
  end

  defp attached(%Data{mode: :fresh} = data, _history), do: restart(data, :stop)

  defp attached(%Data{mode: :rejoin} = data, theirs) do
    Conversations.confirm(data.workbench_id, theirs)

    for {seq, line} <- Conversations.messages_after(data.workbench_id, theirs),
        do: send_line(data, seq, line)

    data = data |> fresh() |> from_record() |> agent_started(:rejoin)
    WorkItemEvents.publish(data.work_item_id, :agent_rejoined)
    {:next_state, :conversing, data}
  end

  defp from_record(%Data{record: %{request_kind: :prompt}} = data),
    do: start_turn_span(%{data | turn: :prompting}, false)

  defp from_record(data), do: %{data | turn: :idle}

  defp agent_started(%Data{agent_started_at: started} = data, mode) when is_integer(started) do
    Telemetry.emit(data, [:agent, :started], %{duration: Telemetry.since(started)}, %{mode: mode})
    %{data | agent_started_at: nil}
  end

  defp agent_started(data, _mode), do: data

  defp start_turn_span(data, intro?) do
    meta = %{harness: data.harness, model: data.settings["model"], intro?: intro?}
    Telemetry.emit(data, [:turn, :start], %{system_time: System.system_time()}, meta)

    %{
      data
      | turn_span: %{
          started: System.monotonic_time(),
          reported: data.record.reported_nano,
          intro?: intro?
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
        cost_nano: data.record.reported_nano - span.reported
      },
      %{
        harness: data.harness,
        model: data.settings["model"],
        intro?: span.intro?,
        outcome: if(outcome == :ok, do: :ok, else: :failed),
        cause: cause(outcome)
      }
    )

    %{data | turn_span: nil}
  end

  defp restart(data, kind) do
    case Acp.restart_allowed(data.record, System.system_time(:millisecond)) do
      {:error, :too_many_stops} ->
        close(data, failure(:too_many_stops))

      {:ok, stops} when kind == :no_stop ->
        reset(data, stops ++ [System.system_time(:millisecond)])

      {:ok, stops} ->
        {:next_state, :stopping, %{data | restart: {kind, stops}, attempts: 0}}
    end
  end

  defp reset(data, stops) do
    record = Acp.restarted(data.record, stops)
    Conversations.reset(data.workbench_id, record)

    {:next_state, :starting_agent,
     %{
       data
       | record: record,
         mode: :fresh,
         attempts: 0,
         turn: :idle,
         retries: 0,
         dirty?: false
     }}
  end

  defp drop_client_messages(workbench_id) do
    receive do
      {:workbench_provider, _id, {:client_message, ^workbench_id, _seq, _text}} ->
        drop_client_messages(workbench_id)
    after
      0 -> :ok
    end
  end

  defp connected(state, %Data{request: nil} = data) when state in @request_states,
    do: {:repeat_state, data, [{:state_timeout, :cancel}]}

  defp connected(state, %Data{request: {_ref, _kind}}) when state in @request_states,
    do: :keep_state_and_data

  defp connected(:awaiting_ready, data), do: {:next_state, :listing, data}

  defp connected(:conversing, data), do: {:next_state, :attaching, %{data | mode: :rejoin}}

  defp connected(state, _data) when state in [:assigning, :preparing], do: :keep_state_and_data

  defp workbench_changed(state, %Workbench{} = workbench, data) do
    recorded =
      Workbenches.update(workbench.id,
        state: workbench.state,
        reference: workbench.reference,
        message: workbench.message
      )

    with {:ok, row} <- recorded do
      WorkItemEvents.publish(data.work_item_id, {:workbench_changed, row})

      if row.state == :ready and state in @creating_states,
        do:
          Telemetry.emit(data, [:workbench, :ready], %{
            duration: Telemetry.since_recorded(row.inserted_at)
          })
    end

    case {state, workbench.state} do
      {:closing, _any} -> :keep_state_and_data
      {_state, :failed} -> close(data, workbench_failed(workbench))
      {state, :ready} when state in @creating_states -> {:next_state, :preparing, forget(data)}
      {_state, _other} -> :keep_state_and_data
    end
  end

  defp ensure_system(%Data{system: system} = data) when is_binary(system), do: {:ok, data}

  defp ensure_system(data) do
    with {:ok, view} <- worker_view(data), do: {:ok, %{data | system: Prompts.system(view)}}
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

  defp load_record(data) do
    case Conversations.fetch(data.workbench_id) do
      %{phase: phase} = record when phase != :start ->
        {:next_state, :attaching, %{data | record: record, mode: :rejoin}}

      %{} = record ->
        {:next_state, :starting_agent, %{data | record: record, mode: :fresh}}

      nil ->
        record = Conversations.insert(data.workbench_id, data.work_item_id)
        {:next_state, :starting_agent, %{data | record: record, mode: :fresh}}
    end
  end

  defp cursor(%Data{mode: :fresh}), do: 0
  defp cursor(%Data{mode: :rejoin, record: record}), do: record.received

  defp client_message(data, seq, text) do
    context = %{settings: data.settings, system: data.system}

    case Acp.receive_message(data.record, seq, text, context) do
      :duplicate -> :keep_state_and_data
      :gap -> {:next_state, :attaching, %{data | mode: :rejoin}}
      {:ok, step} -> step_with_effects(data, step)
    end
  end

  defp apply_step(data, %Acp.Step{record: record, out: out}) do
    data = %{data | record: record}

    if out == [] do
      mark_dirty(data)
    else
      Conversations.save(record, out)
      for {seq, line} <- out, do: send_line(data, seq, line)
      {%{data | dirty?: false}, []}
    end
  end

  defp step_with_effects(data, %Acp.Step{effects: effects} = step) do
    {data, actions} = apply_step(data, step)
    run_effects(effects, data, actions)
  end

  defp mark_dirty(%Data{dirty?: true} = data), do: {data, []}
  defp mark_dirty(data), do: {%{data | dirty?: true}, [{{:timeout, :flush}, @flush_ms, :flush}]}

  defp flush(%Data{dirty?: false} = data), do: data

  defp flush(data) do
    Conversations.save(data.record, [])
    %{data | dirty?: false}
  end

  defp run_effects([], data, actions), do: {:keep_state, data, actions}

  defp run_effects([effect | rest], data, actions) do
    case effect(effect, data, actions) do
      {:keep, data, actions} -> run_effects(rest, data, actions)
      {:done, result} -> result
    end
  end

  defp effect({:ready, _ready}, data, actions) do
    WorkItemEvents.publish(
      data.work_item_id,
      {:agent_started, %{restarted?: data.record.intro == :restarted}}
    )

    continue(decide(agent_started(data, :fresh)), actions)
  end

  defp effect({:tool_request, key, params}, data, actions) do
    {data, more} = start_tool(data, key, params)
    {:keep, data, actions ++ more}
  end

  defp effect({:cost, cost}, data, actions) do
    reported =
      Spend.observe(data.work_item_id, data.settings["model"], data.record.reported_nano, cost)

    if reported == data.record.reported_nano do
      {:keep, data, actions}
    else
      record = %{data.record | reported_nano: reported}
      Conversations.save(record, [])
      WorkItemEvents.publish(data.work_item_id, {:cost_reported, reported})
      {:keep, %{data | record: record}, actions}
    end
  end

  defp effect({:turn_ended, outcome}, data, actions) do
    WorkItemEvents.publish(data.work_item_id, {:turn_ended, outcome})
    continue(turn_ended(stop_turn_span(data, outcome), outcome), actions)
  end

  defp effect({:failed, :workbench_gone}, data, _actions), do: {:done, replace(data)}

  defp effect({:failed, reason}, data, actions),
    do: {:done, close(data, failure(reason), actions)}

  defp continue({:keep_state, data, more}, actions), do: {:keep, data, actions ++ more}

  defp continue({:next_state, state, data, more}, actions),
    do: {:done, {:next_state, state, data, actions ++ more}}

  defp turn_ended(data, outcome) do
    case Turns.after_turn(data.retries, outcome) do
      {:continue, retries} ->
        decide(%{data | turn: :idle, retries: retries})

      {:retry, retries, text, multiplier} ->
        {:keep_state, %{data | turn: :retrying, retries: retries},
         [{{:timeout, :retry_turn}, data.options.timings.turn_retry * multiplier, text}]}

      {:give_up, detail} ->
        close(data, {:blocker, "gave_up", detail})
    end
  end

  defp decide(data) do
    if Turns.idle?(data), do: decide_idle(data), else: {:keep_state, data, []}
  end

  defp decide_idle(data) do
    wake = Work.fetch_worker_wake(WorkerScope.scope(data.work_item_id), data.work_item_id)

    case Turns.next(data, wake) do
      :done -> close(data, :done)
      :introduce -> introduce(read_ok(data))
      {:prompt, text} -> send_prompt(read_ok(data), text)
      :idle -> {:keep_state, read_ok(data), [poll_action(data)]}
      :read_failed -> read_failed(data)
    end
  end

  defp read_ok(data), do: %{data | delay: data.options.timings.wake_retry}

  defp read_failed(data) do
    {:keep_state, %{data | delay: min(data.delay * 2, @max_delay)},
     [{{:timeout, :poll}, data.delay, :poll}]}
  end

  defp introduce(data) do
    case worker_view(data) do
      {:ok, view} ->
        text =
          case data.record.intro do
            :first -> Prompts.first_prompt(view)
            :restarted -> Prompts.restarted()
          end

        text = if data.record.system_in_prompt, do: data.system <> "\n\n" <> text, else: text

        case Acp.prompt(data.record, text, true) do
          {:ok, step} ->
            {data, actions} = apply_step(data, step)
            {:keep_state, start_turn(%{data | turn: :prompting}, true), actions}

          {:error, :already_introduced} ->
            {:keep_state, data, [poll_action(data)]}

          {:error, :too_large} ->
            close(
              data,
              {:blocker, "agent_failed", "A message to the agent was too large to send."}
            )

          {:error, :busy} ->
            {:keep_state, data, [poll_action(data)]}
        end

      {:error, _reason} ->
        read_failed(data)
    end
  end

  defp start_turn(data, intro?) do
    WorkItemEvents.publish(data.work_item_id, {:turn_started, %{intro?: intro?}})
    start_turn_span(data, intro?)
  end

  defp send_prompt(data, text) do
    case Acp.prompt(data.record, text, false) do
      {:ok, step} ->
        {data, actions} = apply_step(data, step)
        {:keep_state, start_turn(%{data | turn: :prompting}, false), actions}

      {:error, :too_large} ->
        close(data, {:blocker, "agent_failed", "A message to the agent was too large to send."})

      {:error, :busy} ->
        {:keep_state, data, [poll_action(data)]}
    end
  end

  defp poll_action(data) do
    interval =
      if data.subscribed?, do: data.options.timings.poll, else: data.options.timings.fast_poll

    {{:timeout, :poll}, interval, :poll}
  end

  defp start_pending_tools(data) do
    Enum.reduce(data.record.pending_tools, {data, []}, fn {key, %{"params" => params}},
                                                          {data, actions} ->
      {data, more} = start_tool(data, key, params)
      {data, actions ++ more}
    end)
  end

  defp start_tool(data, key, params) do
    if key in Map.values(data.tools) do
      {data, []}
    else
      handler = ToolHandler.handler(data.work_item_id, data.options.mcp_server)

      task =
        Task.Supervisor.async_nolink(data.options.tasks, fn -> handler.("mcp/message", params) end)

      {%{data | tools: Map.put(data.tools, task.ref, key)}, []}
    end
  end

  defp tool_answered(data, key, reply) do
    if data.record do
      case Acp.answer(data.record, key, reply) do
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

  defp forget(%Data{request: {ref, _kind}} = data) do
    Process.demonitor(ref, [:flush])
    %{data | request: nil}
  end

  defp close(data, action, actions \\ []) do
    data = %{data | action: action}

    case data.request do
      nil ->
        {:next_state, :closing, data, actions}

      {ref, _kind} ->
        Process.demonitor(ref, [:flush])
        {:next_state, :closing, %{data | request: nil}, actions}
    end
  end

  defp close_cleared(data), do: %{data | attempts: 0, delay: data.options.timings.wake_retry}

  defp closing_step(%Data{destroyed?: false} = data),
    do:
      issue(data, :destroy, fn ->
        WorkbenchProviders.destroy_workbench(Scope.system(), data.provider_id, data.workbench_id)
      end)

  defp closing_step(%Data{action: {:blocker, reason, detail}, blocker_raised?: false} = data) do
    case WorkerScope.raise_blocker(data.work_item_id, reason, detail) do
      :ok ->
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

  defp retry(data),
    do:
      {:keep_state, %{data | delay: min(data.delay * 2, @max_delay)},
       [{:state_timeout, data.delay, :retry}]}

  defp fresh(data), do: %{data | delay: data.options.timings.wake_retry, attempts: 0, silences: 0}

  defp workbench_failed(workbench),
    do: {:blocker, "workbench_failed", workbench.message || "The Workbench failed."}

  defp agent_exited(code),
    do: {:blocker, "agent_exited", "The agent exited#{if code, do: " with code #{code}"}."}

  defp failure(:mcp_unsupported),
    do:
      {:blocker, "harness_unsupported",
       "The Harness cannot work with Matara: it does not declare agentCapabilities.mcpCapabilities.acp."}

  defp failure({:unsupported, message}), do: {:blocker, "harness_unsupported", message}

  defp failure(:too_many_stops),
    do:
      {:blocker, "agent_restarted_too_often",
       "The agent had to be stopped and started again three times within ten minutes."}

  defp failure({:agent_exited, code}), do: agent_exited(code)

  defp failure({:agent_start_failed, reason}),
    do: {:blocker, "agent_start_failed", "The agent could not be started: #{inspect(reason)}"}

  defp failure(reason),
    do: {:blocker, "agent_failed", "The agent session failed: #{inspect(reason)}"}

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
      record: data.record,
      ready?: data.record != nil and data.record.phase == :ready,
      prompting?: data.record != nil and data.record.request_kind == :prompt,
      intro: data.record && data.record.intro,
      turn: data.turn,
      retries: data.retries,
      prepend?: data.record != nil and data.record.system_in_prompt,
      reported: data.record && data.record.reported_nano,
      subscribed?: data.subscribed?
    }
  end

  defp remaining(%{inserted_at: %DateTime{} = at, options: options}),
    do: max(options.timings.ready_after - DateTime.diff(DateTime.utc_now(), at, :millisecond), 0)

  defp remaining(%{options: options}), do: options.timings.ready_after
end
