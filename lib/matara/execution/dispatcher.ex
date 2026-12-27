defmodule Matara.Execution.Dispatcher do
  @moduledoc "Places the open sessions that need a Workbench on offers of connected Workbench Providers."
  use GenServer

  alias Matara.Access.Scope
  alias Matara.Execution.Events.WorkbenchPlaced
  alias Matara.Execution.Events.WorkbenchWaitStarted
  alias Matara.Execution.SessionEvents
  alias Matara.Execution.Sessions
  alias Matara.Execution.SessionServer
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.Workbench
  alias Matara.Execution.WorkbenchCleanup
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkbenchPlacement
  alias Matara.Extensions
  alias Matara.Repo
  alias Matara.WorkbenchProviders

  require Logger

  @max_backoff to_timeout(minute: 1)
  @calm to_timeout(minute: 2)

  defmodule State do
    @moduledoc false
    @enforce_keys [:options]
    defstruct [
      :options,
      offers: %{},
      unknown: MapSet.new(),
      waits: %{},
      monitors: %{},
      failures: %{},
      timers: %{},
      cleaning_up: %{}
    ]
  end

  def child_spec(%TreeConfig{} = options),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [options]}}

  def start_link(%TreeConfig{} = options),
    do: GenServer.start_link(__MODULE__, options, name: options.dispatcher)

  def settle(%TreeConfig{} = options), do: GenServer.call(options.dispatcher, :settle, :infinity)

  @impl true
  def init(%TreeConfig{} = options) do
    Process.put(:"$callers", options.callers)
    WorkbenchProviders.subscribe_to_workbench_providers()
    SessionEvents.subscribe_to_changes()
    Extensions.subscribe_to_faults(options.extensions)
    schedule_tick(options)

    state = %State{
      options: options,
      offers: visible(WorkbenchProviders.list_connected_offers(Scope.system()))
    }

    {:ok, adopt_servers(state), {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state), do: {:noreply, state |> place_all() |> cleanup_all()}

  @impl true
  def handle_call(:settle, _from, state), do: {:reply, :ok, state}

  @impl true
  def handle_info({:session_changed, session_id}, state), do: {:noreply, place(state, session_id)}

  def handle_info({:extension_faults, []}, state), do: {:noreply, replace_waiting(state)}

  def handle_info({:extension_faults, _faults}, state), do: {:noreply, state}

  def handle_info({:workbench_provider, id, :connected}, state) do
    if known?(id) do
      state = %{state | unknown: unknown_unless_known(state, id)}
      {:noreply, state |> cleanup(id) |> replace_waiting()}
    else
      {:noreply, state}
    end
  end

  def handle_info({:workbench_provider, id, :disconnected}, state) do
    {:noreply,
     %{state | offers: Map.delete(state.offers, id), unknown: MapSet.delete(state.unknown, id)}}
  end

  def handle_info({:workbench_provider, id, {:offers, offers}}, state) do
    if known?(id) do
      state = %{
        state
        | offers: Map.put(state.offers, id, offers),
          unknown: MapSet.delete(state.unknown, id)
      }

      {:noreply, replace_waiting(state)}
    else
      {:noreply, state}
    end
  end

  def handle_info({:workbench_provider, _id, {:client_message, _wb, _seq, _text}}, state),
    do: {:noreply, state}

  def handle_info({:workbench_provider, _id, {:messages_ack, _wb, _last_received}}, state),
    do: {:noreply, state}

  def handle_info({:workbench_provider, _id, {:agent_exited, _wb, _code}}, state),
    do: {:noreply, state}

  def handle_info({:retry, session_id}, state) do
    {:noreply, state |> Map.update!(:timers, &Map.delete(&1, session_id)) |> place(session_id)}
  end

  def handle_info(:tick, state) do
    schedule_tick(state.options)
    {:noreply, state |> place_all() |> cleanup_all()}
  end

  def handle_info({ref, _result}, %State{cleaning_up: cleaning_up} = state)
      when is_map_key(cleaning_up, ref) do
    Process.demonitor(ref, [:flush])
    {:noreply, cleanup_finished(state, ref)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %State{cleaning_up: cleaning_up} = state)
      when is_map_key(cleaning_up, ref), do: {:noreply, cleanup_finished(state, ref)}

  def handle_info({:DOWN, ref, :process, _pid, reason}, %State{monitors: monitors} = state)
      when is_map_key(monitors, ref) do
    {session_id, monitors} = Map.pop(monitors, ref)
    state = %{state | monitors: monitors}
    state = if reason == :normal, do: state, else: back_off(state, session_id)
    {:noreply, replace_waiting(state)}
  end

  defp adopt_servers(%State{options: options} = state) do
    options.registry
    |> Registry.select([{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.reduce(state, fn {session_id, pid}, state -> monitor(state, session_id, pid) end)
  end

  defp monitor(state, session_id, pid) do
    ref = Process.monitor(pid)
    %{state | monitors: Map.put(state.monitors, ref, session_id)}
  end

  defp place_all(state),
    do: Enum.reduce(Sessions.list_open_ids(), state, &place(&2, to_string(&1)))

  defp place(state, session_id) do
    with [] <- Registry.lookup(state.options.registry, session_id),
         false <- is_map_key(state.timers, session_id),
         {:ok, session} <- Sessions.fetch_open(session_id) do
      place(state, session, recorded_workbench(state.options, session))
    else
      _placed_or_closed -> stop_waiting(state, session_id)
    end
  end

  defp place(state, session, %Workbench{} = workbench),
    do: state |> stop_waiting(session.id) |> launch(session, workbench, true)

  defp place(state, %{close_requested_at: %DateTime{}} = session, nil) do
    Sessions.finish(session.id, nil, state.options.extensions)
    stop_waiting(state, session.id)
  end

  defp place(state, session, nil), do: select_offer(state, session)

  defp stop_waiting(state, session_id),
    do: %{state | waits: Map.delete(state.waits, to_string(session_id))}

  defp wait(state, session, reason) do
    session_id = to_string(session.id)

    if state.waits[session_id] == reason do
      state
    else
      Sessions.record(session.id, [
        %WorkbenchWaitStarted{session_id: session.id, reason: reason, at: DateTime.utc_now()}
      ])

      %{state | waits: Map.put(state.waits, session_id, reason)}
    end
  end

  defp schedule(state, session_id, delay) do
    with timer when is_reference(timer) <- state.timers[session_id],
         do: Process.cancel_timer(timer)

    timer = Process.send_after(self(), {:retry, session_id}, delay)
    %{state | timers: Map.put(state.timers, session_id, timer)}
  end

  defp back_off(state, session_id) do
    now = System.monotonic_time(:millisecond)

    count =
      case state.failures[session_id] do
        {count, at} when now - at < @calm -> count + 1
        _other -> 1
      end

    delay = min(state.options.timings.backoff * Integer.pow(2, count - 1), @max_backoff)

    state
    |> Map.update!(:failures, &Map.put(&1, session_id, {count, now}))
    |> schedule(session_id, delay)
  end

  defp recorded_workbench(options, session) do
    case Workbenches.fetch_for_session(session.id) do
      {:ok, workbench} ->
        if known?(workbench.provider_id) do
          workbench
        else
          Workbenches.delete(session.id, options.extensions)
          nil
        end

      {:error, :not_found} ->
        nil
    end
  end

  defp select_offer(state, session) do
    if Extensions.healthy?(state.options.extensions),
      do: place_on_offer(state, session),
      else: wait(state, session, "Extensions are not healthy")
  end

  defp place_on_offer(state, session) do
    need = %{
      requires: session.requires,
      granted:
        WorkbenchProviders.list_granted_workbench_provider_ids(Scope.system(), session.floor_id)
    }

    case WorkbenchPlacement.select(
           need,
           state.offers,
           MapSet.to_list(state.unknown),
           Workbenches.used()
         ) do
      {:ok, provider_id, offer} -> record_and_launch(state, session, provider_id, offer)
      {:error, reason} -> wait(state, session, reason)
    end
  end

  defp record_and_launch(state, session, provider_id, offer) do
    attrs = [
      id: Matara.Ids.new_workbench_id(),
      session_id: session.id,
      provider_id: provider_id,
      offer: offer,
      state: :creating
    ]

    placed = %WorkbenchPlaced{
      session_id: session.id,
      workbench_id: attrs[:id],
      at: DateTime.utc_now()
    }

    {:ok, workbench} =
      Repo.transact(fn ->
        Sessions.record(session.id, [placed])
        Workbenches.insert(attrs)
      end)

    SessionEvents.publish(session.id, {:workbench_changed, workbench})
    state |> stop_waiting(session.id) |> launch(session, workbench, false)
  end

  defp launch(state, session, workbench, resume?) do
    session_id = to_string(session.id)

    case SessionServer.start(state.options, %{
           session: session,
           workbench: workbench,
           resume: resume?
         }) do
      {:ok, pid} ->
        monitor(state, session_id, pid)

      {:error, {:already_started, _pid}} ->
        state

      {:error, reason} ->
        Logger.error("Could not start the server of #{session_id}: #{inspect(reason)}")
        back_off(state, session_id)
    end
  end

  defp replace_waiting(state), do: state.waits |> Map.keys() |> Enum.reduce(state, &place(&2, &1))

  defp cleanup_finished(state, ref),
    do: %{state | cleaning_up: Map.delete(state.cleaning_up, ref)}

  defp known?(id), do: WorkbenchProviders.workbench_provider_exists?(Scope.system(), id)

  defp visible(offers), do: Map.filter(offers, fn {id, _offers} -> known?(id) end)

  defp unknown_unless_known(state, id),
    do: if(Map.has_key?(state.offers, id), do: state.unknown, else: MapSet.put(state.unknown, id))

  defp cleanup_all(state), do: Enum.reduce(Map.keys(state.offers), state, &cleanup(&2, &1))

  defp cleanup(state, provider_id) do
    if provider_id in Map.values(state.cleaning_up) do
      state
    else
      task =
        Task.Supervisor.async_nolink(state.options.tasks, fn ->
          WorkbenchCleanup.run(provider_id)
        end)

      %{state | cleaning_up: Map.put(state.cleaning_up, task.ref, provider_id)}
    end
  end

  defp schedule_tick(options), do: Process.send_after(self(), :tick, options.timings.resync)
end
