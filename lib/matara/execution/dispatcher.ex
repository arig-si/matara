defmodule Matara.Execution.Dispatcher do
  @moduledoc "Places the Work Items that need a Workbench on offers of connected Workbench Providers."
  use GenServer

  alias Matara.Access.Scope
  alias Matara.Execution.Conversation
  alias Matara.Execution.LlmWorker
  alias Matara.Execution.Placement
  alias Matara.Execution.Workbenches
  alias Matara.Execution.WorkerScope
  alias Matara.Floors
  alias Matara.Revisions
  alias Matara.Revisions.Station
  alias Matara.Work
  alias Matara.WorkbenchProviders

  @running_states ~w(in_handoff in_work)
  @max_attempts 240
  @max_backoff to_timeout(minute: 1)
  @calm to_timeout(minute: 2)
  @registry Matara.Execution.Registry
  @tasks Matara.Execution.TaskSupervisor
  @waiting_table :execution_waiting
  @batch 20

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def ensure(work_item_id), do: GenServer.cast(__MODULE__, {:ensure, to_string(work_item_id)})
  def sweep, do: GenServer.call(__MODULE__, :sweep, :infinity)

  def explain_wait(work_item_id) do
    case :ets.lookup(@waiting_table, to_string(work_item_id)) do
      [{_id, reason}] -> {:ok, reason}
      [] -> :error
    end
  rescue
    ArgumentError -> :error
  end

  def settle, do: GenServer.call(__MODULE__, :settle)

  @impl true
  def init(_opts) do
    WorkbenchProviders.subscribe_to_workbench_providers()
    schedule_tick()

    state = %{
      offers: %{},
      waiting: %{},
      workers: %{},
      attempts: %{},
      timers: %{},
      failures: %{},
      tasks: %{},
      reconciling: MapSet.new(),
      pending: MapSet.new(),
      needs_offer: %{},
      unknown: MapSet.new()
    }

    :ets.new(@waiting_table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, adopt_existing(state), {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state) do
    state = %{state | offers: WorkbenchProviders.list_connected_offers(Scope.system())}
    {:noreply, state |> start_sweep() |> reconcile_all()}
  end

  @impl true
  def handle_call(:sweep, _from, state) do
    state = Enum.reduce(running_work_item_ids(), state, &place/2)
    {:reply, :ok, state}
  end

  def handle_call(:settle, _from, state) do
    state = Enum.reduce(state.pending, %{state | pending: MapSet.new()}, &place/2)
    {:reply, :ok, state}
  end

  @impl true
  def handle_cast({:ensure, work_item_id}, state), do: {:noreply, enqueue(state, [work_item_id])}

  @impl true
  def handle_info({:workbench_provider, id, :connected}, state) do
    state = %{state | unknown: unknown_unless_known(state, id)}
    {:noreply, state |> reconcile(id) |> replace_waiting()}
  end

  def handle_info({:workbench_provider, id, :disconnected}, state),
    do:
      {:noreply,
       %{state | offers: Map.delete(state.offers, id), unknown: MapSet.delete(state.unknown, id)}}

  def handle_info({:workbench_provider, id, {:offers, offers}}, state),
    do:
      {:noreply,
       replace_waiting(%{
         state
         | offers: Map.put(state.offers, id, offers),
           unknown: MapSet.delete(state.unknown, id)
       })}

  def handle_info({:workbench_provider, _id, _event}, state), do: {:noreply, state}

  def handle_info({:retry, work_item_id}, state),
    do: {:noreply, place(work_item_id, %{state | timers: Map.delete(state.timers, work_item_id)})}

  def handle_info(:tick, state) do
    schedule_tick()
    {:noreply, state |> start_sweep() |> reconcile_all()}
  end

  def handle_info(:drain, state) do
    {batch, rest} = Enum.split(state.pending, @batch)
    state = %{state | pending: MapSet.new(rest)}
    state = Enum.reduce(batch, state, &place/2)
    if rest != [], do: send(self(), :drain)
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{tasks: tasks} = state)
      when is_map_key(tasks, ref), do: {:noreply, finish_task(state, ref)}

  def handle_info({:DOWN, _ref, :process, pid, reason}, state) do
    {gone, workers} =
      Map.split_with(state.workers, fn {_work_item_id, worker} -> worker == pid end)

    state = %{state | workers: workers}

    state =
      Enum.reduce(Map.keys(gone), state, fn work_item_id, state ->
        if reason == :normal, do: state, else: back_off(work_item_id, state)
      end)

    {:noreply, replace_waiting(state)}
  end

  def handle_info({ref, result}, %{tasks: tasks} = state) when is_map_key(tasks, ref) do
    Process.demonitor(ref, [:flush])
    {kind, provider_id} = Map.fetch!(tasks, ref)
    state = finish_task(state, ref)
    {:noreply, task_result(kind, provider_id, result, state)}
  end

  def handle_info(_message, state), do: {:noreply, state}

  defp enqueue(state, work_item_ids) do
    if MapSet.size(state.pending) == 0 and work_item_ids != [], do: send(self(), :drain)
    %{state | pending: Enum.reduce(work_item_ids, state.pending, &MapSet.put(&2, &1))}
  end

  defp put_waiting(state, work_item_id, reason, needs_offer \\ nil) do
    :ets.insert(@waiting_table, {work_item_id, reason})

    %{
      state
      | waiting: Map.put(state.waiting, work_item_id, reason),
        needs_offer:
          if(needs_offer,
            do: Map.put(state.needs_offer, work_item_id, needs_offer),
            else: Map.delete(state.needs_offer, work_item_id)
          )
    }
  end

  defp drop_waiting(state, work_item_id) do
    :ets.delete(@waiting_table, work_item_id)

    %{
      state
      | waiting: Map.delete(state.waiting, work_item_id),
        needs_offer: Map.delete(state.needs_offer, work_item_id)
    }
  end

  defp adopt_existing(state) do
    @registry
    |> Registry.select([{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.reduce(state, fn {work_item_id, pid}, state -> track(state, work_item_id, pid) end)
  end

  defp track(state, work_item_id, pid) do
    if state.workers[work_item_id] != pid, do: Process.monitor(pid)

    drop_waiting(%{state | workers: Map.put(state.workers, work_item_id, pid)}, work_item_id)
  end

  defp back_off(work_item_id, state) do
    now = System.monotonic_time(:millisecond)

    count =
      case state.failures[work_item_id] do
        {count, at} when now - at < @calm -> count + 1
        _ -> 1
      end

    delay = min(backoff_ms() * Integer.pow(2, count - 1), @max_backoff)

    state
    |> Map.update!(:failures, &Map.put(&1, work_item_id, {count, now}))
    |> schedule(work_item_id, delay)
  end

  defp schedule(state, work_item_id, delay) do
    with timer when is_reference(timer) <- state.timers[work_item_id],
         do: Process.cancel_timer(timer)

    timer = Process.send_after(self(), {:retry, work_item_id}, delay)
    %{state | timers: Map.put(state.timers, work_item_id, timer)}
  end

  defp replace_waiting(%{needs_offer: needs} = state) when map_size(needs) == 0, do: state

  defp replace_waiting(state) do
    used = Workbenches.used()

    {state, ready, _grants} =
      Enum.reduce(state.needs_offer, {state, [], %{}}, fn {work_item_id, need},
                                                          {state, ready, grants} ->
        {granted, grants} = granted(grants, need.floor_id)

        case choose(need.requires, granted, state, used) do
          {:ok, _provider_id, _offer} ->
            {state, [work_item_id | ready], grants}

          {:error, reason} ->
            {put_waiting(state, work_item_id, reason, need), ready, grants}
        end
      end)

    enqueue(state, ready)
  end

  defp granted(grants, floor_id) do
    case grants do
      %{^floor_id => ids} ->
        {ids, grants}

      _ ->
        ids = WorkbenchProviders.list_granted_workbench_provider_ids(Scope.system(), floor_id)
        {ids, Map.put(grants, floor_id, ids)}
    end
  end

  defp place(work_item_id, state) do
    case wanted(work_item_id, state) do
      {:ok, item, station} ->
        place(item, station, %{state | attempts: Map.delete(state.attempts, work_item_id)})

      :unwanted ->
        drop_waiting(%{state | attempts: Map.delete(state.attempts, work_item_id)}, work_item_id)

      {:later, reason} ->
        later(work_item_id, reason, state)
    end
  end

  defp wanted(work_item_id, state) do
    with false <- Map.has_key?(state.workers, work_item_id),
         {:ok, item} <- fetch_item(work_item_id),
         true <- item.state in @running_states,
         {:ok, false} <- blocked?(item),
         {:ok, station} <- fetch_station(item) do
      {:ok, item, station}
    else
      true -> :unwanted
      false -> :unwanted
      {:ok, true} -> :unwanted
      {:later, _reason} = later -> later
    end
  end

  defp fetch_item(work_item_id) do
    case Work.fetch_work_item(work_item_id) do
      {:ok, item} -> {:ok, item}
      {:error, _reason} -> {:later, "the Work Item is not readable yet"}
    end
  end

  defp fetch_station(item) do
    case Revisions.fetch_runtime_station(Scope.system(), item.station_id) do
      {:ok, station} -> {:ok, station}
      {:error, _reason} -> {:later, "the Station of the Work Item is not readable yet"}
    end
  end

  defp later(work_item_id, reason, state) do
    attempts = Map.get(state.attempts, work_item_id, 0) + 1

    if attempts > @max_attempts do
      drop_waiting(%{state | attempts: Map.delete(state.attempts, work_item_id)}, work_item_id)
    else
      state
      |> schedule(work_item_id, retry_ms())
      |> put_waiting(work_item_id, reason)
      |> Map.update!(:attempts, &Map.put(&1, work_item_id, attempts))
    end
  end

  defp place(item, station, state) do
    work_item_id = to_string(item.id)

    case recorded_workbench(item.id) do
      {:ok, workbench} ->
        launch(item, station, workbench, true, state)

      {:error, :not_found} ->
        requires = Station.required_labels(station)
        floor_id = floor_id(item)
        {granted, _grants} = granted(%{}, floor_id)

        case choose(requires, granted, state, Workbenches.used()) do
          {:ok, provider_id, offer} ->
            state |> drop_waiting(work_item_id) |> start_worker(item, station, provider_id, offer)

          {:error, reason} ->
            put_waiting(state, work_item_id, reason, %{requires: requires, floor_id: floor_id})
        end
    end
  end

  defp recorded_workbench(work_item_id) do
    with {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id) do
      if WorkbenchProviders.workbench_provider_exists?(Scope.system(), workbench.provider_id) do
        {:ok, workbench}
      else
        Workbenches.delete(workbench.id)
        {:error, :not_found}
      end
    end
  end

  defp choose(requires, granted, %{offers: offers, unknown: unknown}, used) do
    allowed = Map.filter(offers, fn {provider_id, _offers} -> provider_id in granted end)

    result =
      if map_size(offers) > 0 and map_size(allowed) == 0,
        do: {:error, "no connected Workbench Provider is granted to the Floor"},
        else: Placement.choose(requires, allowed, used)

    case result do
      {:error, reason} ->
        if MapSet.size(unknown) > 0,
          do:
            {:error,
             reason <> " (a connected Workbench Provider has not reported its offers yet)"},
          else: result

      ok ->
        ok
    end
  end

  defp unknown_unless_known(state, id),
    do: if(Map.has_key?(state.offers, id), do: state.unknown, else: MapSet.put(state.unknown, id))

  defp floor_id(item),
    do: Revisions.station_launch_details([item.station_id])[item.station_id].floor_id

  defp start_worker(state, item, station, provider_id, offer) do
    attrs = [
      id: Matara.Ids.new_workbench_id(),
      work_item_id: item.id,
      provider_id: provider_id,
      offer: offer,
      state: :creating
    ]

    case Workbenches.insert(attrs) do
      {:ok, workbench} ->
        launch(item, station, workbench, false, state)

      {:error, _changeset} ->
        later(to_string(item.id), "the Workbench could not be recorded", state)
    end
  end

  defp launch(item, station, workbench, resume?, state) do
    work_item_id = to_string(item.id)

    result =
      LlmWorker.start(%{
        work_item_id: work_item_id,
        workbench_id: to_string(workbench.id),
        provider_id: workbench.provider_id,
        offer: workbench.offer,
        inserted_at: workbench.inserted_at,
        harness: Station.harness_name(station),
        settings: Station.harness_settings(station),
        resume: resume?
      })

    case result do
      {:ok, pid} ->
        track(state, work_item_id, pid)

      {:error, {:already_started, pid}} ->
        track(state, work_item_id, pid)

      {:error, _reason} ->
        if !resume?, do: Workbenches.delete(workbench.id)
        later(work_item_id, "the worker of the Work Item could not be started", state)
    end
  end

  defp blocked?(%{worker: nil}), do: {:ok, false}

  defp blocked?(item) do
    work_item = Work.get_work_item!(WorkerScope.scope(item.id), to_string(item.id))
    {:ok, work_item.blockers != []}
  rescue
    Ecto.NoResultsError -> {:later, "the Work Item is not readable yet"}
  end

  defp running_work_item_ids do
    nil
    |> floor_ids([])
    |> Enum.flat_map(&running_work_item_ids(&1, nil, []))
  end

  defp start_sweep(state) do
    if MapSet.member?(state.reconciling, :sweep),
      do: state,
      else: start_task(state, :sweep, :sweep, &running_work_item_ids/0)
  end

  defp floor_ids(after_id, acc) do
    case Floors.list_all_floors(Scope.system(), page_params(after_id)) do
      {:ok, page} ->
        acc = Enum.reduce(page.data, acc, &[&1.id | &2])
        if page.next_after, do: floor_ids(page.next_after, acc), else: acc

      {:error, _reason} ->
        acc
    end
  end

  defp running_work_item_ids(floor_id, after_id, acc) do
    case Work.list_work_item_states_on_floor(floor_id, [], page_params(after_id)) do
      {:ok, page} ->
        acc =
          Enum.reduce(page.data, acc, fn row, acc ->
            if row.state in @running_states, do: [to_string(row.id) | acc], else: acc
          end)

        if page.next_after, do: running_work_item_ids(floor_id, page.next_after, acc), else: acc

      {:error, _reason} ->
        acc
    end
  end

  defp page_params(nil), do: %{"limit" => 100}
  defp page_params(after_id), do: %{"limit" => 100, "after" => to_string(after_id)}

  defp reconcile_all(state), do: Enum.reduce(Map.keys(state.offers), state, &reconcile(&2, &1))

  defp reconcile(state, provider_id) do
    if MapSet.member?(state.reconciling, provider_id),
      do: state,
      else:
        start_task(state, :list, provider_id, fn ->
          WorkbenchProviders.list_workbenches(Scope.system(), provider_id)
        end)
  end

  defp start_task(state, kind, provider_id, fun) do
    task = Task.Supervisor.async_nolink(@tasks, fun)

    %{
      state
      | tasks: Map.put(state.tasks, task.ref, {kind, provider_id}),
        reconciling: MapSet.put(state.reconciling, provider_id)
    }
  end

  defp finish_task(state, ref) do
    {{_kind, provider_id}, tasks} = Map.pop(state.tasks, ref)
    %{state | tasks: tasks, reconciling: MapSet.delete(state.reconciling, provider_id)}
  end

  defp task_result(:sweep, _provider_id, ids, state) when is_list(ids),
    do: enqueue(state, Enum.reject(ids, &Map.has_key?(state.workers, &1)))

  defp task_result(:list, provider_id, {:ok, listed}, state) do
    rows = Map.new(Workbenches.list_for_provider(provider_id), &{to_string(&1.id), &1})

    strays =
      for workbench <- listed, not is_map_key(rows, workbench.id), do: {workbench.id, nil, nil}

    idle =
      for {_id, row} <- rows,
          not Map.has_key?(state.workers, to_string(row.work_item_id)),
          wanted(to_string(row.work_item_id), state) == :unwanted,
          do: {to_string(row.id), row.id, to_string(row.work_item_id)}

    case strays ++ idle do
      [] ->
        state

      destroys ->
        start_task(state, :destroy, provider_id, fn -> destroy_all(provider_id, destroys) end)
    end
  end

  defp task_result(_kind, _provider_id, _result, state), do: state

  defp destroy_all(provider_id, destroys) do
    for {workbench_id, row_id, work_item_id} <- destroys do
      with :ok <- WorkbenchProviders.destroy_workbench(Scope.system(), provider_id, workbench_id),
           true <- row_id != nil do
        Conversation.close(work_item_id)
        Workbenches.delete(row_id)
      end
    end
  end

  defp schedule_tick,
    do: Process.send_after(self(), :tick, Application.fetch_env!(:matara, :execution_sweep_ms))

  defp retry_ms, do: Application.fetch_env!(:matara, :execution_wake_retry_ms)
  defp backoff_ms, do: Application.fetch_env!(:matara, :execution_backoff_ms)
end
