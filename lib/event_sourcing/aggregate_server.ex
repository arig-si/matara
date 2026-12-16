defmodule EventSourcing.AggregateServer do
  @moduledoc false
  use GenServer, restart: :temporary

  alias Ecto.Multi
  alias EventSourcing.Aggregate
  alias EventSourcing.Streams

  @idle_timeout to_timeout(minute: 5)

  defstruct [:store, :stream_name, :aggregate, :state, version: 0]

  def execute(pid, action, opts), do: GenServer.call(pid, {:execute, action, opts})

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: opts[:name])

  @impl true
  def init(opts) do
    if callers = opts[:callers], do: Process.put(:"$callers", callers)
    aggregate = Keyword.fetch!(opts, :aggregate)

    server = %__MODULE__{
      store: Keyword.fetch!(opts, :store),
      stream_name: Keyword.fetch!(opts, :stream_name),
      aggregate: aggregate,
      state: aggregate.initial
    }

    {:ok, server, {:continue, :load}}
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
         {:ok, _changes} <- commit(server, events, opts) do
      version = server.version + length(events)
      {{:ok, state, version}, %{server | state: state, version: version}}
    else
      {:error, {:event_store, :stream}, :wrong_expected_version, _changes} = error ->
        server = catch_up(server)

        if attempts_left > 1 do
          execute_command(server, action, opts, attempts_left - 1)
        else
          {error, server}
        end

      error ->
        {error, server}
    end
  end

  defp commit(_server, [], _opts), do: {:ok, %{}}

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
  end
end
