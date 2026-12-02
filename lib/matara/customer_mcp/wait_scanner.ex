defmodule Matara.CustomerMcp.WaitScanner do
  @moduledoc false
  use GenServer

  alias Matara.CustomerMcp.{Store, WaitSupervisor, WaitWorker}

  @scan_interval_ms 1_000
  @batch_size 64

  def start_link({_supervisor, automatic} = args) do
    opts = if automatic, do: [name: __MODULE__], else: []
    GenServer.start_link(__MODULE__, args, opts)
  end

  @impl true
  def init({supervisor, automatic}) do
    if automatic, do: send(self(), :tick)
    {:ok, %{supervisor: supervisor, automatic: automatic, scan_queued: false, workers: %{}}}
  end

  @impl true
  def handle_cast(:wake, state), do: {:noreply, queue_scan(state)}

  @impl true
  def handle_call({:claim, now}, _from, state) do
    {ids, state} = claim(now, state)
    {:reply, ids, state}
  end

  def handle_call({:purge, now}, _from, state), do: {:reply, Store.purge(now), state}

  def handle_call({:worker_pid, id}, _from, state) do
    case state.workers[id] do
      {pid, _ref} -> {:reply, pid, state}
      nil -> {:reply, nil, state}
    end
  end

  @impl true
  def handle_info(:tick, state) do
    Process.send_after(self(), :tick, @scan_interval_ms)
    send(self(), :purge)
    {:noreply, queue_scan(state)}
  end

  def handle_info(:claim, state) do
    {ids, state} = claim(nil, %{state | scan_queued: false})
    state = if length(ids) == @batch_size, do: queue_scan(state), else: state
    {:noreply, state}
  end

  def handle_info(:purge, state) do
    if Store.purge(nil) == {:ok, @batch_size}, do: send(self(), :purge)
    {:noreply, state}
  end

  def handle_info({{:wait_worker, id}, ref, :process, pid, _reason}, state) do
    {:noreply, remove_worker(state, id, pid, ref)}
  end

  defp remove_worker(state, id, pid, ref) do
    case state.workers do
      %{^id => {^pid, ^ref}} -> %{state | workers: Map.delete(state.workers, id)}
      _ -> state
    end
  end

  defp queue_scan(%{scan_queued: true} = state), do: state

  defp queue_scan(state) do
    send(self(), :claim)
    %{state | scan_queued: true}
  end

  defp claim(now, state) do
    case Store.claim(now) do
      {:ok, tasks} ->
        workers = WaitSupervisor.children(state.supervisor, DynamicSupervisor)
        ids = Enum.map(tasks, & &1.id)
        state = Enum.reduce(tasks, state, &launch(&1, &2, workers, now))
        {ids, state}

      {:error, _} ->
        {[], state}
    end
  end

  defp launch(_task, state, nil, _now) do
    # A restarting DynamicSupervisor will pick it up on lease expiry.
    state
  end

  defp launch(task, state, workers, now) do
    case DynamicSupervisor.start_child(workers, {WaitWorker, {task, state.automatic}}) do
      {:ok, pid} when not state.automatic ->
        ref = Process.monitor(pid, tag: {:wait_worker, task.id})
        WaitWorker.recheck(pid, now)
        %{state | workers: Map.put(state.workers, task.id, {pid, ref})}

      _ ->
        state
    end
  end
end
