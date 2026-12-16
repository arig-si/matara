defmodule EventSourcing.AggregateServer do
  @moduledoc false
  use GenServer, restart: :temporary

  alias Ecto.Multi
  alias EventSourcing.Aggregate
  alias EventSourcing.AggregateSupervisor
  alias EventSourcing.Streams

  @idle_timeout to_timeout(minute: 5)

  defstruct [:store, :stream_name, :aggregate, :state, version: 0]

  def execute(store, stream_name, aggregate, action, opts) do
    server = %__MODULE__{
      store: store,
      stream_name: stream_name,
      aggregate: aggregate,
      state: aggregate.initial
    }

    call(server, {:execute, action, opts}, 1)
  end

  defp call(server, request, retries) do
    callers = [self() | Process.get(:"$callers", [])]
    child = {__MODULE__, [server: server, callers: callers]}

    with {:ok, pid} <-
           AggregateSupervisor.lookup_or_start(server.store, server.stream_name, child) do
      GenServer.call(pid, request, :infinity)
    end
  catch
    :exit, {reason, {GenServer, :call, [_pid, ^request, :infinity]}}
    when reason in [:normal, :noproc] and retries > 0 ->
      call(server, request, retries - 1)
  end

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])

  @impl true
  def init(opts) do
    Process.put(:"$callers", Keyword.fetch!(opts, :callers))
    {:ok, Keyword.fetch!(opts, :server), {:continue, :load}}
  end

  @impl true
  def handle_continue(:load, server), do: {:noreply, catch_up(server), @idle_timeout}

  @impl true
  def handle_call({:execute, action, opts}, _from, server) do
    {attempts_left, opts} = Keyword.pop(opts, :attempts, 1)
    {timeout, opts} = Keyword.pop(opts, :idle_timeout, @idle_timeout)
    {reply, server} = execute_command(server, action, opts, attempts_left)
    {:reply, reply, server, timeout}
  end

  @impl true
  def handle_info(:timeout, server), do: {:stop, :normal, server}

  defp catch_up(server) do
    records = server.store.stream(server.stream_name, server.version + 1)
    {state, version} = Aggregate.replay(server.aggregate, records, {server.state, server.version})
    %{server | state: state, version: version}
  end

  defp execute_command(server, action, opts, attempts_left) do
    with {:ok, events, state} <- Aggregate.execute(server.aggregate, server.state, action),
         :ok <- commit(server, events, opts) do
      {{:ok, state}, %{server | state: state, version: server.version + length(events)}}
    else
      :version_conflict ->
        server = catch_up(server)

        if attempts_left > 1 do
          execute_command(server, action, opts, attempts_left - 1)
        else
          {{:error, :wrong_expected_version}, server}
        end

      {:error, _reason} = error ->
        {error, server}
    end
  end

  defp commit(_server, [], _opts), do: :ok

  defp commit(server, events, opts) do
    {projections, opts} = Keyword.pop(opts, :projections, [])
    encoded = Enum.map(events, server.aggregate.encode)
    repo = server.store.repo()

    events
    |> Enum.reduce(Multi.new(), fn event, multi ->
      Enum.reduce(projections, multi, & &1.(&2, event))
    end)
    |> Multi.append(Streams.append(server.stream_name, server.version, encoded, opts))
    |> repo.transaction()
    |> case do
      {:ok, _changes} -> :ok
      {:error, {:event_store, :stream}, :wrong_expected_version, _changes} -> :version_conflict
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end
end
