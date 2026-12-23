defmodule Matara.Extensions.Hub do
  @moduledoc "Keeps one connection with each registered Extension and knows whether they are healthy."
  use GenServer

  alias Matara.Extensions
  alias Matara.Extensions.Connection
  alias Matara.Extensions.Health

  require Logger

  def child_spec(options),
    do: %{
      id: Keyword.get(options, :name, __MODULE__),
      start: {__MODULE__, :start_link, [options]}
    }

  def start_link(options) do
    options = Keyword.put_new(options, :name, __MODULE__)
    GenServer.start_link(__MODULE__, options, name: options[:name])
  end

  def healthy?(hub), do: call(hub, :healthy?, false)
  def faults(hub), do: call(hub, :faults, [])
  def connected(hub), do: call(hub, :connected, [])
  def connection(hub, identifier), do: call(hub, {:connection, identifier}, nil)

  defp call(hub, message, not_running) do
    if GenServer.whereis(hub), do: GenServer.call(hub, message), else: not_running
  end

  @impl true
  def init(options) do
    Process.put(:"$callers", Keyword.get(options, :callers, []))
    {:ok, supervisor} = DynamicSupervisor.start_link(strategy: :one_for_one)
    Extensions.subscribe_to_registrations()

    state = %{
      name: options[:name],
      timings: Keyword.get(options, :timings, []),
      supervisor: supervisor,
      connections: %{},
      faults: nil,
      logged: []
    }

    {:ok, state, {:continue, :sync}}
  end

  @impl true
  def format_status(status), do: Map.update!(status, :state, &redact/1)

  defp redact(state) do
    connections =
      Map.new(state.connections, fn {identifier, connection} ->
        {identifier, put_in(connection.target.key, "[redacted]")}
      end)

    %{state | connections: connections}
  end

  @impl true
  def handle_continue(:sync, state), do: {:noreply, sync(state)}

  @impl true
  def handle_call(:healthy?, _from, state), do: {:reply, state.faults == [], state}
  def handle_call(:faults, _from, state), do: {:reply, state.faults, state}

  def handle_call(:connected, _from, state),
    do: {:reply, Health.connected(statuses(state)), state}

  def handle_call({:connection, identifier}, _from, state) do
    case state.connections do
      %{^identifier => %{status: {:up, _announced}, pid: pid}} -> {:reply, pid, state}
      _not_up -> {:reply, nil, state}
    end
  end

  @impl true
  def handle_info(:extension_registrations, state), do: {:noreply, sync(state)}

  def handle_info({:extension_status, identifier, pid, status}, state) do
    case state.connections do
      %{^identifier => %{pid: ^pid} = connection} ->
        connections = Map.put(state.connections, identifier, %{connection | status: status})
        {:noreply, assess(%{state | connections: connections})}

      _replaced ->
        {:noreply, state}
    end
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    case Enum.find(state.connections, fn {_identifier, connection} -> connection.ref == ref end) do
      {identifier, connection} ->
        Logger.error("The connection with Extension #{identifier} crashed: #{inspect(reason)}")
        restarted = start_connection(state, connection.target, :down)
        connections = Map.put(state.connections, identifier, restarted)
        {:noreply, assess(%{state | connections: connections})}

      nil ->
        {:noreply, state}
    end
  end

  defp sync(state) do
    targets = Map.new(Extensions.connection_targets(), &{&1.identifier, &1})

    {kept, dropped} =
      Map.split_with(state.connections, fn {identifier, connection} ->
        match?(%{^identifier => _}, targets) and
          targets[identifier].registered_at == connection.target.registered_at
      end)

    Enum.each(dropped, fn {_identifier, connection} -> close(connection) end)

    connections =
      Map.new(targets, fn {identifier, target} ->
        {identifier,
         Map.get_lazy(kept, identifier, fn -> start_connection(state, target, :connecting) end)}
      end)

    assess(%{state | connections: connections})
  end

  defp start_connection(_state, %{key: nil} = target, _status),
    do: %{target: target, pid: nil, ref: nil, status: :down}

  defp start_connection(state, target, status) do
    spec =
      {Connection,
       identifier: target.identifier,
       websocket_url: target.websocket_url,
       key: target.key,
       hub: self(),
       timings: state.timings}

    {:ok, pid} = DynamicSupervisor.start_child(state.supervisor, spec)
    %{target: target, pid: pid, ref: Process.monitor(pid), status: status}
  end

  defp close(%{pid: nil}), do: :ok

  defp close(%{pid: pid, ref: ref}) do
    Process.demonitor(ref, [:flush])
    Connection.close(pid)
  end

  defp assess(state) do
    statuses = statuses(state)
    faults = Health.faults(statuses)
    texts = Enum.map(faults, &elem(&1, 1))

    settled =
      for {identifier, text} <- faults, statuses[identifier] != :connecting, do: text

    Enum.each(settled -- state.logged, &Logger.warning/1)

    if texts != state.faults, do: Extensions.publish_faults(state.name, texts)

    %{state | faults: texts, logged: settled}
  end

  defp statuses(state),
    do:
      Map.new(state.connections, fn {identifier, connection} ->
        {identifier, connection.status}
      end)
end
