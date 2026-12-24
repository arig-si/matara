defmodule Matara.Execution.Dispatcher do
  @moduledoc "Places the Work Items that need a Workbench on offers of connected Workbench Providers. Reading a Work Item happens in tasks; choosing an offer and recording the Workbench is all that is serialized here."
  use GenServer

  alias Matara.Access.Scope
  alias Matara.Execution.DispatcherDecisions
  alias Matara.Execution.LlmWorker
  alias Matara.Execution.Timekeeping
  alias Matara.Execution.TreeConfig
  alias Matara.Execution.WorkbenchCleanup
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkbenchPlacement
  alias Matara.Execution.WorkItemEvents
  alias Matara.Execution.WorkItemNeeds
  alias Matara.Execution.WorkItemResync
  alias Matara.Extensions
  alias Matara.WorkbenchProviders

  require Logger

  @max_prepares 16
  @max_attempts 240
  @max_backoff to_timeout(minute: 1)
  @calm to_timeout(minute: 2)
  @projection_lag_ms to_timeout(second: 5)

  defmodule State do
    @moduledoc false
    @enforce_keys [:options]
    defstruct [
      :options,
      offers: %{},
      unknown: MapSet.new(),
      needs_offer: %{},
      preparing: %{},
      pending: MapSet.new(),
      monitors: %{},
      failures: %{},
      timers: %{},
      attempts: %{},
      cleaning_up: %{},
      again: MapSet.new(),
      releasing: %{},
      closed: %{},
      resyncing: nil,
      settlers: []
    ]
  end

  def child_spec(%TreeConfig{} = options),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [options]}}

  def start_link(%TreeConfig{} = options),
    do: GenServer.start_link(__MODULE__, options, name: options.dispatcher)

  def ensure(%TreeConfig{} = options, work_item_id),
    do: GenServer.cast(options.dispatcher, {:ensure, to_string(work_item_id)})

  def resync(%TreeConfig{} = options), do: GenServer.call(options.dispatcher, :resync, :infinity)

  def hold(%TreeConfig{} = options, work_item_id) do
    GenServer.call(options.dispatcher, {:hold, to_string(work_item_id)})
  catch
    :exit, _reason -> :busy
  end

  def release(%TreeConfig{} = options, work_item_id),
    do: GenServer.cast(options.dispatcher, {:release, to_string(work_item_id)})

  def settle(%TreeConfig{} = options), do: GenServer.call(options.dispatcher, :settle, :infinity)

  def explain_wait(%TreeConfig{} = options, work_item_id) do
    with tid when tid != :undefined <- :ets.whereis(options.waiting),
         [{_id, reason}] <- :ets.lookup(tid, to_string(work_item_id)) do
      {:ok, reason}
    else
      _unknown -> :error
    end
  end

  @impl true
  def init(%TreeConfig{} = options) do
    Process.put(:"$callers", options.callers)
    :ets.new(options.waiting, [:named_table, :public, :set, read_concurrency: true])
    WorkbenchProviders.subscribe_to_workbench_providers()
    Extensions.subscribe_to_faults(options.extensions)
    schedule_tick(options)

    state = %State{
      options: options,
      offers: visible(WorkbenchProviders.list_connected_offers(Scope.system()))
    }

    {:ok, adopt_workers(state), {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state), do: {:noreply, state |> start_resync() |> cleanup_all()}

  @impl true
  def handle_call(:resync, from, state),
    do: {:noreply, %{state | settlers: [from | state.settlers]} |> start_resync() |> release()}

  def handle_call({:hold, work_item_id}, {pid, _tag}, state) do
    if Registry.lookup(state.options.registry, work_item_id) == [] and
         not is_map_key(state.releasing, work_item_id) and cleaning_up?(state, pid) do
      {:reply, :ok, %{state | releasing: Map.put(state.releasing, work_item_id, pid)}}
    else
      {:reply, :busy, state}
    end
  end

  def handle_call(:settle, from, state),
    do: {:noreply, release(%{state | settlers: [from | state.settlers]})}

  @impl true
  def handle_cast({:ensure, work_item_id}, state),
    do: {:noreply, state |> prepare(work_item_id) |> release()}

  def handle_cast({:release, work_item_id}, state) do
    state = %{state | releasing: Map.delete(state.releasing, work_item_id)}
    {:noreply, state |> prepare(work_item_id) |> release()}
  end

  @impl true
  def handle_info({:extension_faults, []}, state),
    do: {:noreply, state |> replace_waiting() |> release()}

  def handle_info({:extension_faults, _faults}, state), do: {:noreply, state}

  def handle_info({:workbench_provider, id, :connected}, state) do
    if known?(id) do
      state = %{state | unknown: unknown_unless_known(state, id)}
      {:noreply, state |> cleanup(id) |> replace_waiting() |> release()}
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

      {:noreply, state |> replace_waiting() |> release()}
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

  def handle_info({:retry, work_item_id}, state),
    do:
      {:noreply,
       state
       |> Map.update!(:timers, &Map.delete(&1, work_item_id))
       |> prepare(work_item_id)
       |> release()}

  def handle_info(:tick, state) do
    schedule_tick(state.options)
    {:noreply, state |> start_resync() |> cleanup_all() |> release()}
  end

  def handle_info({ref, result}, %State{preparing: preparing} = state)
      when is_map_key(preparing, ref) do
    Process.demonitor(ref, [:flush])
    {work_item_id, preparing} = Map.pop(preparing, ref)
    state = %{state | preparing: preparing}

    state =
      case DispatcherDecisions.read_finished(MapSet.member?(state.again, work_item_id), result) do
        :read_again ->
          state |> Map.update!(:again, &MapSet.delete(&1, work_item_id)) |> prepare(work_item_id)

        {:use, result} ->
          prepared(state, work_item_id, result)
      end

    {:noreply, state |> next_pending() |> release()}
  end

  def handle_info({ref, result}, %State{resyncing: ref} = state) do
    Process.demonitor(ref, [:flush])
    state = %{state | resyncing: nil}
    {:noreply, state |> resynced(result) |> release()}
  end

  def handle_info({ref, _result}, %State{cleaning_up: cleaning_up} = state)
      when is_map_key(cleaning_up, ref) do
    Process.demonitor(ref, [:flush])
    {_provider_id, pid} = cleaning_up[ref]
    {:noreply, state |> cleanup_finished(ref, pid) |> release()}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %State{preparing: preparing} = state)
      when is_map_key(preparing, ref) do
    {work_item_id, preparing} = Map.pop(preparing, ref)
    Logger.error("Reading Work Item #{work_item_id} for placement crashed: #{inspect(reason)}")
    state = %{state | preparing: preparing, again: MapSet.delete(state.again, work_item_id)}
    {:noreply, state |> next_pending() |> release()}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, %State{resyncing: ref} = state) do
    Logger.error("The resync of Work Items crashed: #{inspect(reason)}")
    {:noreply, release(%{state | resyncing: nil})}
  end

  def handle_info({:DOWN, ref, :process, pid, _reason}, %State{cleaning_up: rec} = state)
      when is_map_key(rec, ref), do: {:noreply, state |> cleanup_finished(ref, pid) |> release()}

  def handle_info({:DOWN, ref, :process, _pid, reason}, %State{monitors: monitors} = state)
      when is_map_key(monitors, ref) do
    {work_item_id, monitors} = Map.pop(monitors, ref)
    state = %{state | monitors: monitors}

    state =
      if reason == :normal,
        do: closed(state, work_item_id),
        else: back_off(state, work_item_id)

    {:noreply, state |> replace_waiting() |> release()}
  end

  defp adopt_workers(%State{options: options} = state) do
    options.registry
    |> Registry.select([{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.reduce(state, fn {work_item_id, pid}, state -> monitor(state, work_item_id, pid) end)
  end

  defp monitor(state, work_item_id, pid) do
    ref = Process.monitor(pid)
    %{state | monitors: Map.put(state.monitors, ref, work_item_id)}
  end

  defp prepare(%State{preparing: preparing} = state, work_item_id) do
    cond do
      work_item_id in Map.values(preparing) ->
        %{state | again: MapSet.put(state.again, work_item_id)}

      map_size(preparing) >= @max_prepares ->
        %{state | pending: MapSet.put(state.pending, work_item_id)}

      true ->
        start_prepare(state, work_item_id)
    end
  end

  defp start_prepare(state, work_item_id) do
    task =
      Task.Supervisor.async_nolink(state.options.tasks, fn ->
        WorkItemNeeds.fetch(work_item_id)
      end)

    %{state | preparing: Map.put(state.preparing, task.ref, work_item_id)}
  end

  defp next_pending(%State{pending: pending} = state) do
    case Enum.take(pending, 1) do
      [] ->
        state

      [work_item_id] ->
        state |> Map.put(:pending, MapSet.delete(pending, work_item_id)) |> prepare(work_item_id)
    end
  end

  defp prepared(state, work_item_id, {:ok, need}),
    do: state |> drop_need(work_item_id) |> place(need)

  defp prepared(state, work_item_id, :unwanted), do: forget(state, work_item_id)

  defp forget(state, work_item_id) do
    if :ets.take(state.options.waiting, work_item_id) != [],
      do: Timekeeping.workbench_wait_ended(work_item_id)

    drop_need(state, work_item_id)
  end

  defp drop_need(state, work_item_id) do
    %{
      state
      | needs_offer: Map.delete(state.needs_offer, work_item_id),
        attempts: Map.delete(state.attempts, work_item_id)
    }
  end

  defp later(state, %{work_item_id: work_item_id} = need, reason) do
    attempts = Map.get(state.attempts, work_item_id, 0) + 1

    if attempts > @max_attempts do
      forget(state, work_item_id)
    else
      explain(state, need, reason)

      state
      |> schedule(work_item_id, state.options.timings.wake_retry)
      |> Map.update!(:attempts, &Map.put(&1, work_item_id, attempts))
    end
  end

  defp explain(state, %{work_item_id: work_item_id} = need, reason) do
    if :ets.lookup(state.options.waiting, work_item_id) != [{work_item_id, reason}] do
      :ets.insert(state.options.waiting, {work_item_id, reason})
      Timekeeping.workbench_wait_started(need.item.work_order_id, work_item_id, reason)
    end
  end

  defp schedule(state, work_item_id, delay) do
    with timer when is_reference(timer) <- state.timers[work_item_id],
         do: Process.cancel_timer(timer)

    timer = Process.send_after(self(), {:retry, work_item_id}, delay)
    %{state | timers: Map.put(state.timers, work_item_id, timer)}
  end

  defp back_off(state, work_item_id) do
    now = System.monotonic_time(:millisecond)

    count =
      case state.failures[work_item_id] do
        {count, at} when now - at < @calm -> count + 1
        _other -> 1
      end

    delay = min(state.options.timings.backoff * Integer.pow(2, count - 1), @max_backoff)

    state
    |> Map.update!(:failures, &Map.put(&1, work_item_id, {count, now}))
    |> schedule(work_item_id, delay)
  end

  defp place(state, need) do
    work_item_id = need.work_item_id

    cond do
      Registry.lookup(state.options.registry, work_item_id) != [] ->
        forget(state, work_item_id)

      is_map_key(state.releasing, work_item_id) ->
        later(state, need, "its Workbench is being released")

      true ->
        place_free(state, need)
    end
  end

  defp place_free(state, need) do
    case recorded_workbench(state.options, need.item.id) do
      {:ok, workbench} -> state |> forget(need.work_item_id) |> launch(need, workbench, true)
      :none -> select_offer(state, need)
    end
  end

  defp recorded_workbench(options, work_item_id) do
    case Workbenches.fetch_for_work_item(work_item_id) do
      {:ok, workbench} ->
        if WorkbenchProviders.workbench_provider_exists?(Scope.system(), workbench.provider_id) do
          {:ok, workbench}
        else
          Workbenches.delete(workbench.id, options.extensions)
          :none
        end

      {:error, :not_found} ->
        :none
    end
  end

  defp select_offer(state, need) do
    if Extensions.healthy?(state.options.extensions),
      do: place_on_offer(state, need),
      else: wait(state, need, "Extensions are not healthy")
  end

  defp place_on_offer(state, need) do
    case WorkbenchPlacement.select(
           need,
           state.offers,
           MapSet.to_list(state.unknown),
           Workbenches.used()
         ) do
      {:ok, provider_id, offer} ->
        record_and_launch(state, need, provider_id, offer)

      {:error, reason} ->
        wait(state, need, reason)
    end
  end

  defp wait(state, need, reason) do
    explain(state, need, reason)
    %{state | needs_offer: Map.put(state.needs_offer, need.work_item_id, need)}
  end

  defp record_and_launch(state, need, provider_id, offer) do
    attrs = [
      id: Matara.Ids.new_workbench_id(),
      work_item_id: need.item.id,
      provider_id: provider_id,
      offer: offer,
      state: :creating
    ]

    case Workbenches.insert(attrs) do
      {:ok, workbench} ->
        :ets.delete(state.options.waiting, need.work_item_id)
        Timekeeping.workbench_wait_ended(need.work_item_id)
        WorkItemEvents.publish(need.work_item_id, {:workbench_changed, workbench})
        launch(state, need, workbench, false)

      {:error, %Ecto.Changeset{}} ->
        forget(state, need.work_item_id)
    end
  end

  defp launch(state, need, workbench, resume?) do
    args = %{
      work_order_id: need.item.work_order_id,
      work_item_id: need.work_item_id,
      workbench_id: to_string(workbench.id),
      provider_id: workbench.provider_id,
      offer: workbench.offer,
      inserted_at: workbench.inserted_at,
      harness: need.harness,
      settings: need.settings,
      resume: resume?
    }

    case LlmWorker.start(state.options, args) do
      {:ok, pid} ->
        monitor(state, need.work_item_id, pid)

      {:error, {:already_started, _pid}} ->
        state

      {:error, reason} ->
        Logger.error("Could not start the worker of #{need.work_item_id}: #{inspect(reason)}")

        :back_off = DispatcherDecisions.launch_failed(reason)
        back_off(state, need.work_item_id)
    end
  end

  defp replace_waiting(%State{needs_offer: needs} = state) when map_size(needs) == 0, do: state

  defp replace_waiting(state) do
    used = Workbenches.used()
    unknown = MapSet.to_list(state.unknown)

    {state, ready} =
      Enum.reduce(state.needs_offer, {state, []}, fn {work_item_id, need}, {state, ready} ->
        case WorkbenchPlacement.select(need, state.offers, unknown, used) do
          {:ok, _provider_id, _offer} ->
            {state, [work_item_id | ready]}

          {:error, reason} ->
            explain(state, need, reason)
            {state, ready}
        end
      end)

    Enum.reduce(ready, state, &prepare(&2, &1))
  end

  defp cleaning_up?(state, pid),
    do: Enum.any?(state.cleaning_up, fn {_ref, {_provider_id, task_pid}} -> task_pid == pid end)

  defp cleanup_finished(state, ref, pid) do
    {held, releasing} =
      Enum.split_with(state.releasing, fn {_id, task_pid} -> task_pid == pid end)

    state = %{
      state
      | cleaning_up: Map.delete(state.cleaning_up, ref),
        releasing: Map.new(releasing)
    }

    Enum.reduce(held, state, fn {work_item_id, _pid}, state -> prepare(state, work_item_id) end)
  end

  defp closed(state, work_item_id),
    do: %{
      state
      | closed: Map.put(state.closed, work_item_id, System.monotonic_time(:millisecond))
    }

  defp known?(id), do: WorkbenchProviders.workbench_provider_exists?(Scope.system(), id)

  defp visible(offers), do: Map.filter(offers, fn {id, _offers} -> known?(id) end)

  defp unknown_unless_known(state, id),
    do: if(Map.has_key?(state.offers, id), do: state.unknown, else: MapSet.put(state.unknown, id))

  defp start_resync(%State{resyncing: nil} = state) do
    task =
      Task.Supervisor.async_nolink(state.options.tasks, fn ->
        WorkItemResync.running_work_item_ids()
      end)

    %{state | resyncing: task.ref}
  end

  defp start_resync(state), do: state

  defp resynced(state, {:ok, ids}) do
    now = System.monotonic_time(:millisecond)
    closed = DispatcherDecisions.recent(state.closed, now, @projection_lag_ms)

    state =
      state.needs_offer
      |> Map.keys()
      |> DispatcherDecisions.waiting_to_forget(ids)
      |> Enum.reduce(%{state | closed: closed}, &forget(&2, &1))

    ids
    |> DispatcherDecisions.to_prepare(
      closed,
      now,
      @projection_lag_ms,
      &(Registry.lookup(state.options.registry, &1) != [])
    )
    |> Enum.reduce(state, &prepare(&2, &1))
  end

  defp resynced(state, {:error, reason}) do
    Logger.warning("The resync of Work Items could not list them all: #{inspect(reason)}")
    state
  end

  defp cleanup_all(state), do: Enum.reduce(Map.keys(state.offers), state, &cleanup(&2, &1))

  defp cleanup(state, provider_id) do
    if Enum.any?(state.cleaning_up, fn {_ref, {id, _pid}} -> id == provider_id end) do
      state
    else
      options = state.options

      task =
        Task.Supervisor.async_nolink(options.tasks, fn ->
          WorkbenchCleanup.run(options, provider_id)
        end)

      %{state | cleaning_up: Map.put(state.cleaning_up, task.ref, {provider_id, task.pid})}
    end
  end

  defp release(%State{settlers: []} = state), do: state

  defp release(%State{} = state) do
    if idle?(state) do
      for from <- state.settlers, do: GenServer.reply(from, :ok)
      %{state | settlers: []}
    else
      state
    end
  end

  defp idle?(state),
    do: state.preparing == %{} and MapSet.size(state.pending) == 0 and is_nil(state.resyncing)

  defp schedule_tick(options), do: Process.send_after(self(), :tick, options.timings.resync)
end
