defmodule Matara.Extensions.Connections.Manager do
  @moduledoc "Keeps one connection with each registered Extension and writes down whether they are healthy."
  use GenServer

  alias Matara.Extensions.Connections
  alias Matara.Extensions.Connections.Connection
  alias Matara.Extensions.Health
  alias Matara.Extensions.Registrations

  require Logger

  @read_retry 1_000

  def start_link(options), do: GenServer.start_link(__MODULE__, options, name: options[:name])

  @impl true
  def init(options) do
    Process.put(:"$callers", Keyword.get(options, :callers, []))
    Registrations.subscribe_to_registrations()

    state = %{
      name: options[:name],
      registry: options[:registry],
      tasks: options[:tasks],
      supervisor: options[:connections],
      timings: Keyword.get(options, :timings, []),
      handlers: Keyword.get(options, :handlers, %{}),
      read: Keyword.get(options, :read, &Registrations.connection_targets/0),
      targets: nil,
      disabled: [],
      monitors: %{},
      crashes: %{},
      retry: nil,
      logged: []
    }

    {:ok, state, {:continue, :sync}}
  end

  @impl true
  def handle_continue(:sync, state), do: {:noreply, sync(state)}

  @impl true
  def handle_info(message, state) when message in [:extension_registrations, :read_again],
    do: {:noreply, sync(state)}

  def handle_info({:extension_status, _identifier}, state), do: {:noreply, assess(state)}

  def handle_info({:extension_stable, identifier}, state),
    do: {:noreply, %{state | crashes: Map.delete(state.crashes, identifier)}}

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    {{identifier, _registered_at} = key, monitors} = Map.pop(state.monitors, ref)
    state = %{state | monitors: monitors}

    case state.targets do
      %{^key => target} ->
        state = count_crash(state, identifier, reason)
        {:noreply, state |> start_connection(key, target) |> assess()}

      _not_wanted ->
        {:noreply, assess(state)}
    end
  end

  defp count_crash(state, _identifier, :normal), do: state

  defp count_crash(state, identifier, reason) do
    Logger.error("The connection with Extension #{identifier} crashed: #{describe(reason)}")
    Map.update!(state, :crashes, &Map.update(&1, identifier, 1, fn n -> n + 1 end))
  end

  defp describe({%exception{}, _stacktrace}), do: inspect(exception)
  defp describe({reason, _stacktrace}) when is_atom(reason), do: inspect(reason)
  defp describe(reason) when is_atom(reason), do: inspect(reason)
  defp describe(_reason), do: "an unexpected exit"

  defp sync(state) do
    if state.retry, do: Process.cancel_timer(state.retry)

    case read(state) do
      {:ok, registrations} ->
        {enabled, disabled} = Enum.split_with(registrations, & &1.enabled)
        targets = Map.new(enabled, &{{&1.identifier, &1.registered_at}, &1})
        disabled = Enum.map(disabled, & &1.identifier)
        reconcile(%{state | targets: targets, disabled: disabled, retry: nil})

      :error ->
        retry = Process.send_after(self(), :read_again, @read_retry)
        state = %{state | retry: retry}
        if state.targets, do: state, else: assess(state)
    end
  end

  defp read(state) do
    {:ok, state.read.()}
  catch
    kind, reason ->
      Logger.error(
        "Could not read the registered Extensions: " <>
          Exception.format_banner(kind, reason, __STACKTRACE__)
      )

      :error
  end

  defp reconcile(state) do
    running = running(state)

    for {key, pid, _status} <- running, not is_map_key(state.targets, key) do
      Connection.close(pid)
    end

    monitored = Map.values(state.monitors)

    state =
      for {key, pid, _status} <- running,
          is_map_key(state.targets, key),
          key not in monitored,
          reduce: state do
        state -> monitor(state, key, pid)
      end

    present = Enum.map(running, &elem(&1, 0))

    state =
      for {key, target} <- state.targets, key not in present, reduce: state do
        state -> start_connection(state, key, target)
      end

    assess(state)
  end

  defp running(state),
    do: Registry.select(state.registry, [{{:"$1", :"$2", :"$3"}, [], [{{:"$1", :"$2", :"$3"}}]}])

  defp start_connection(state, _key, %{key: nil}), do: state
  defp start_connection(state, _key, %{websocket_url: ""}), do: state

  defp start_connection(state, {identifier, _registered_at} = key, target) do
    spec =
      {Connection,
       name: {:via, Registry, {state.registry, key, :connecting}},
       registry: state.registry,
       registry_key: key,
       tasks: state.tasks,
       identifier: identifier,
       websocket_url: target.websocket_url,
       key: target.key,
       connection_manager: state.name,
       handlers: state.handlers,
       crashes: Map.get(state.crashes, identifier, 0),
       timings: state.timings}

    case DynamicSupervisor.start_child(state.supervisor, spec) do
      {:ok, pid} -> monitor(state, key, pid)
      {:error, {:already_started, pid}} -> monitor(state, key, pid)
    end
  end

  defp monitor(state, key, pid),
    do: %{state | monitors: Map.put(state.monitors, Process.monitor(pid), key)}

  defp assess(state) do
    running = if state.targets, do: running(state), else: []
    by_key = Map.new(running, fn {key, pid, status} -> {key, {pid, status}} end)

    current =
      for {{identifier, _} = key, target} <- state.targets || %{}, into: %{} do
        {pid, status} = Map.get(by_key, key, {nil, missing_status(target)})
        {identifier, {pid, status}}
      end

    statuses = Map.new(current, fn {identifier, {_pid, status}} -> {identifier, status} end)

    faults =
      if state.targets,
        do: Health.faults(statuses, state.disabled),
        else: [{nil, Health.unread()}]

    settled =
      for {identifier, text} <- faults, statuses[identifier] != :connecting, do: text

    Enum.each(settled -- state.logged, &Logger.warning/1)
    publish(state.name, Enum.map(faults, &elem(&1, 1)), statuses, current)

    %{state | logged: settled}
  end

  defp missing_status(%{key: nil}), do: :down
  defp missing_status(%{websocket_url: ""}), do: :down
  defp missing_status(_target), do: :connecting

  defp publish(name, faults, statuses, current) do
    [faults: faults_before] = :ets.lookup(name, :faults)
    [statuses: statuses_before] = :ets.lookup(name, :statuses)

    connections =
      for {identifier, {pid, {:up, _}}} <- current, into: %{}, do: {identifier, pid}

    connected = Health.connected(statuses)

    :ets.insert(name,
      faults: faults,
      connected: connected,
      healthy_connected: if(faults == [], do: connected, else: :unhealthy),
      connections: connections,
      statuses: statuses
    )

    if faults != faults_before, do: Connections.publish_faults(name, faults)
    if statuses != statuses_before, do: Connections.publish_statuses(name, statuses)
  end
end
