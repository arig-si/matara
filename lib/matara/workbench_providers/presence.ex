defmodule Matara.WorkbenchProviders.Presence do
  @moduledoc false
  use GenServer

  alias Matara.WorkbenchProviders.Connections
  alias Matara.WorkbenchProviders.Events

  @table __MODULE__

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  def watch(id), do: GenServer.call(__MODULE__, {:watch, id, self()})

  def put_offers(id, offers) do
    if Connections.whereis(id) == self() and :ets.update_element(@table, id, {3, offers}),
      do: :ok,
      else: :not_connected
  end

  def offers(id) do
    case :ets.lookup(@table, id) do
      [{_id, _pid, :unknown}] -> {:error, :not_known_yet}
      [{_id, _pid, offers}] -> {:ok, offers}
      [] -> {:error, :not_connected}
    end
  end

  def known_offers do
    for {id, _pid, offers} <- :ets.tab2list(@table), is_list(offers), into: %{}, do: {id, offers}
  end

  @impl true
  def init(nil) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])

    {:ok,
     Enum.reduce(Connections.all(), %{}, fn {id, pid}, monitors -> rewatch(monitors, id, pid) end)}
  end

  @impl true
  def handle_call({:watch, id, pid}, _from, monitors) do
    ref = Process.monitor(pid)
    :ets.insert(@table, {id, pid, :unknown})
    {:reply, :ok, Map.put(monitors, ref, {id, pid})}
  end

  defp rewatch(monitors, id, pid) do
    ref = Process.monitor(pid)
    :ets.insert(@table, {id, pid, :unknown})
    send(pid, :retry_offers)
    Map.put(monitors, ref, {id, pid})
  end

  @impl true
  def handle_info({:DOWN, ref, :process, _pid, _reason}, monitors) do
    {{id, pid}, monitors} = Map.pop(monitors, ref)
    :ets.match_delete(@table, {id, pid, :_})
    if Connections.whereis(id) in [nil, pid], do: Events.publish(id, :disconnected)
    {:noreply, monitors}
  end
end
