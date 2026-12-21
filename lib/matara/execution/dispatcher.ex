defmodule Matara.Execution.Dispatcher do
  @moduledoc "Places the Work Items that need a Workbench on offers of connected Workbench Providers."
  use GenServer

  alias Matara.Access.Scope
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

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  def ensure(work_item_id), do: GenServer.cast(__MODULE__, {:ensure, to_string(work_item_id)})
  def sweep, do: GenServer.call(__MODULE__, :sweep, :infinity)

  def explain_wait(work_item_id),
    do: GenServer.call(__MODULE__, {:explain_wait, to_string(work_item_id)})

  def settle, do: GenServer.call(__MODULE__, :settle)

  @impl true
  def init(_opts) do
    WorkbenchProviders.subscribe_to_workbench_providers()
    schedule_tick()
    {:ok, %{offers: %{}, waiting: %{}, workers: %{}, attempts: %{}}, {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, state) do
    state = %{state | offers: WorkbenchProviders.list_connected_offers()}
    {:noreply, state |> sweep_work_items() |> reconcile_all()}
  end

  @impl true
  def handle_call(:sweep, _from, state), do: {:reply, :ok, sweep_work_items(state)}

  def handle_call(:settle, _from, state), do: {:reply, :ok, state}

  def handle_call({:explain_wait, work_item_id}, _from, state),
    do: {:reply, Map.fetch(state.waiting, work_item_id), state}

  @impl true
  def handle_cast({:ensure, work_item_id}, state), do: {:noreply, place(work_item_id, state)}

  @impl true
  def handle_info({:workbench_provider, id, :connected}, state) do
    offers = Map.put_new(state.offers, id, [])
    reconcile(id, state)
    {:noreply, replace_waiting(%{state | offers: offers})}
  end

  def handle_info({:workbench_provider, id, :disconnected}, state),
    do: {:noreply, %{state | offers: Map.delete(state.offers, id)}}

  def handle_info({:workbench_provider, id, {:offers, offers}}, state),
    do: {:noreply, replace_waiting(%{state | offers: Map.put(state.offers, id, offers)})}

  def handle_info({:workbench_provider, _id, _event}, state), do: {:noreply, state}

  def handle_info({:retry, work_item_id}, state), do: {:noreply, place(work_item_id, state)}

  def handle_info(:tick, state) do
    schedule_tick()
    {:noreply, state |> sweep_work_items() |> reconcile_all()}
  end

  def handle_info({:DOWN, _ref, :process, pid, reason}, state) do
    {gone, workers} =
      Map.split_with(state.workers, fn {_work_item_id, worker} -> worker == pid end)

    state = %{state | workers: workers}

    state =
      if reason == :normal, do: state, else: gone |> Map.keys() |> Enum.reduce(state, &place/2)

    {:noreply, replace_waiting(state)}
  end

  defp replace_waiting(state), do: state.waiting |> Map.keys() |> Enum.reduce(state, &place/2)

  defp place(work_item_id, state) do
    case wanted(work_item_id, state) do
      {:ok, item, station} ->
        place(item, station, %{state | attempts: Map.delete(state.attempts, work_item_id)})

      :unwanted ->
        %{
          state
          | waiting: Map.delete(state.waiting, work_item_id),
            attempts: Map.delete(state.attempts, work_item_id)
        }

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
      %{
        state
        | waiting: Map.delete(state.waiting, work_item_id),
          attempts: Map.delete(state.attempts, work_item_id)
      }
    else
      Process.send_after(self(), {:retry, work_item_id}, retry_ms())

      %{
        state
        | waiting: Map.put(state.waiting, work_item_id, reason),
          attempts: Map.put(state.attempts, work_item_id, attempts)
      }
    end
  end

  defp place(item, station, state) do
    work_item_id = to_string(item.id)

    case recorded_workbench(item.id) do
      {:ok, workbench} ->
        launch(item, station, workbench, true, state)

      {:error, :not_found} ->
        case choose(Station.required_labels(station), floor_id(item), state.offers) do
          {:ok, provider_id, offer} ->
            start_worker(item, station, provider_id, offer, state)

          {:error, reason} ->
            %{state | waiting: Map.put(state.waiting, work_item_id, reason)}
        end
    end
  end

  defp recorded_workbench(work_item_id) do
    with {:ok, workbench} <- Workbenches.fetch_for_work_item(work_item_id) do
      if WorkbenchProviders.workbench_provider_exists?(workbench.provider_id) do
        {:ok, workbench}
      else
        Workbenches.delete(workbench.id)
        {:error, :not_found}
      end
    end
  end

  defp choose(requires, floor_id, offers) do
    granted = WorkbenchProviders.list_granted_workbench_provider_ids(floor_id)
    allowed = Map.filter(offers, fn {provider_id, _offers} -> provider_id in granted end)

    if map_size(offers) > 0 and map_size(allowed) == 0,
      do: {:error, "no connected Workbench Provider is granted to the Floor"},
      else: Placement.choose(requires, allowed, Workbenches.used())
  end

  defp floor_id(item),
    do: Revisions.station_launch_details([item.station_id])[item.station_id].floor_id

  defp start_worker(item, station, provider_id, offer, state) do
    id = Matara.Ids.new_workbench_id()

    {:ok, workbench} =
      Workbenches.insert(
        id: id,
        work_item_id: item.id,
        provider_id: provider_id,
        offer: offer,
        state: :creating
      )

    launch(item, station, workbench, false, state)
  end

  defp launch(item, station, workbench, resume?, state) do
    work_item_id = to_string(item.id)

    {:ok, pid} =
      LlmWorker.start(%{
        work_item_id: work_item_id,
        workbench_id: to_string(workbench.id),
        provider_id: workbench.provider_id,
        offer: workbench.offer,
        harness: Station.harness_name(station),
        settings: Station.harness_settings(station),
        resume: resume?
      })

    Process.monitor(pid)

    %{
      state
      | workers: Map.put(state.workers, work_item_id, pid),
        waiting: Map.delete(state.waiting, work_item_id)
    }
  end

  defp reconcile_all(state) do
    for provider_id <- Map.keys(state.offers), do: reconcile(provider_id, state)
    state
  end

  defp schedule_tick,
    do: Process.send_after(self(), :tick, Application.fetch_env!(:matara, :execution_sweep_ms))

  defp retry_ms, do: Application.fetch_env!(:matara, :execution_wake_retry_ms)

  defp reconcile(provider_id, state) do
    live = state.workers |> Map.keys() |> MapSet.new()

    Task.start(fn ->
      destroy_unrecorded(provider_id)
      unwanted(Map.new(Workbenches.list_for_provider(provider_id), &{to_string(&1.id), &1}), live)
    end)
  end

  defp destroy_unrecorded(provider_id) do
    with {:ok, listed} <- WorkbenchProviders.list_workbenches(provider_id) do
      recorded = Map.new(Workbenches.list_for_provider(provider_id), &{to_string(&1.id), true})

      for workbench <- listed,
          not is_map_key(recorded, workbench.id),
          do: WorkbenchProviders.destroy_workbench(provider_id, workbench.id)
    end
  end

  defp unwanted(rows, live) do
    idle = for {_id, row} <- rows, to_string(row.work_item_id) not in live, do: row
    ids = Enum.map(idle, & &1.work_item_id)
    states = Work.work_item_states(ids)

    for row <- idle, state = states[row.work_item_id], state.state not in @running_states do
      if WorkbenchProviders.destroy_workbench(row.provider_id, to_string(row.id)) == :ok,
        do: Workbenches.delete(row.id)
    end
  end

  defp blocked?(%{worker: nil}), do: {:ok, false}

  defp blocked?(item) do
    work_item = Work.get_work_item!(WorkerScope.scope(item.id), to_string(item.id))
    {:ok, work_item.blockers != []}
  rescue
    Ecto.NoResultsError -> {:later, "the Work Item is not readable yet"}
  end

  defp sweep_work_items(state) do
    floor_ids = all_floor_ids(nil, [])

    floor_ids
    |> Enum.flat_map(&running_work_item_ids(&1, nil, []))
    |> Enum.reduce(state, &place/2)
  end

  defp all_floor_ids(after_id, acc) do
    {:ok, page} = Floors.list_all_floors(Scope.system(), page_params(after_id))
    acc = acc ++ Enum.map(page.data, & &1.id)
    if page.next_after, do: all_floor_ids(page.next_after, acc), else: acc
  end

  defp running_work_item_ids(floor_id, after_id, acc) do
    {:ok, page} = Work.list_work_item_states_on_floor(floor_id, [], page_params(after_id))

    acc =
      acc ++ for(row <- page.data, row.state in @running_states, do: to_string(row.id))

    if page.next_after, do: running_work_item_ids(floor_id, page.next_after, acc), else: acc
  end

  defp page_params(nil), do: %{"limit" => 100}
  defp page_params(after_id), do: %{"limit" => 100, "after" => to_string(after_id)}
end
