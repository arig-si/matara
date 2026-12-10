defmodule Matara.EventStore.ProjectionServer do
  @moduledoc false
  use GenServer

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.Projection
  alias Matara.EventStore.ProjectionPosition
  alias Matara.EventStore.Streams
  alias Matara.EventStore.Subscriptions
  alias Matara.Repo

  require Logger

  @notifications Matara.EventStore.Notifications
  @max_backoff 30_000

  def start_link({%Projection{} = projection, opts}),
    do: GenServer.start_link(__MODULE__, {projection, opts}, name: name(projection))

  def await(%Projection{} = projection, stream_name, stream_version, timeout \\ 5_000) do
    GenServer.call(name(projection), {:await, stream_name, stream_version}, timeout)
  catch
    :exit, {:noproc, _call} -> {:error, :projection_not_running}
    :exit, {:timeout, _call} -> {:error, :timeout}
  end

  defp name(projection),
    do:
      {:via, Registry,
       {Subscriptions.registry(), {:projection, projection.partition, projection.name}}}

  @impl true
  def init({projection, opts}) do
    if callers = opts[:callers], do: Process.put(:"$callers", callers)
    {:ok, partition_id} = Streams.create_partition(projection.partition)

    Repo.insert_all(
      ProjectionPosition,
      [%{partition_stream_id: partition_id, name: projection.name}],
      on_conflict: :nothing,
      conflict_target: [:partition_stream_id, :name]
    )

    position =
      Repo.get_by!(ProjectionPosition, partition_stream_id: partition_id, name: projection.name)

    if Keyword.get(opts, :listen, true),
      do: Postgrex.Notifications.listen(@notifications, Streams.channel())

    state = %{
      projection: projection,
      partition_id: partition_id,
      position_id: position.id,
      last_seen: position.last_seen,
      waiters: [],
      failures: 0,
      timer: nil,
      batch_size: Keyword.get(opts, :batch_size, 100),
      poll_interval: Keyword.get(opts, :poll_interval, 5_000)
    }

    {:ok, state, {:continue, :catch_up}}
  end

  @impl true
  def handle_continue(:catch_up, state), do: {:noreply, catch_up(state)}

  @impl true
  def handle_call({:await, stream_name, stream_version}, from, state) do
    case Streams.partition_position(state.partition_id, stream_name, stream_version) do
      nil ->
        {:reply, {:error, :event_not_found}, state}

      position when position <= state.last_seen ->
        {:reply, :ok, state}

      position ->
        state = %{state | waiters: [{position, from} | state.waiters]}
        {:noreply, state, {:continue, :catch_up}}
    end
  end

  @impl true
  def handle_info({:notification, _pid, _ref, _channel, _payload}, state),
    do: {:noreply, catch_up(state)}

  def handle_info(:tick, state), do: {:noreply, read(%{state | timer: nil})}

  defp catch_up(%{failures: failures} = state) when failures > 0, do: state
  defp catch_up(state), do: read(state)

  defp read(state) do
    events =
      Streams.read_subscription(state.partition_id, nil, state.last_seen + 1, state.batch_size)

    case events do
      [] ->
        schedule(state, state.poll_interval)

      events ->
        case commit(state, events) do
          {:ok, last_seen, handled} ->
            after_commit(state.projection, handled)

            %{state | last_seen: last_seen, failures: 0}
            |> reply_waiters()
            |> read_more(length(events))

          {:moved, last_seen} ->
            %{state | last_seen: last_seen, failures: 0} |> reply_waiters() |> read()

          {:error, reason} ->
            fail(state, events, reason)
        end
    end
  end

  defp read_more(state, count) when count < state.batch_size,
    do: schedule(state, state.poll_interval)

  defp read_more(state, _count), do: read(state)

  defp commit(state, events) do
    %{projection: projection, position_id: position_id, last_seen: last_seen} = state
    last = List.last(events).event_number

    events
    |> Enum.reduce(move_position(position_id, last_seen, last), fn event, multi ->
      Multi.run(multi, {:event_store, :projection, event.event_number}, fn repo, _changes ->
        handle(repo, projection, event)
      end)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, changes} ->
        {:ok, last, Enum.map(events, &changes[{:event_store, :projection, &1.event_number}])}

      {:error, {:event_store, :projection, :position}, :moved, _changes} ->
        {:moved, last_seen(state)}

      {:error, step, reason, _changes} ->
        {:error, "step #{inspect(step)}: #{inspect(reason)}"}
    end
  catch
    kind, reason -> {:error, Exception.format(kind, reason, __STACKTRACE__)}
  end

  defp after_commit(%Projection{after_commit: nil}, _handled), do: :ok
  defp after_commit(%Projection{after_commit: fun}, handled), do: Enum.each(handled, fun)

  defp move_position(position_id, from, to) do
    Multi.run(Multi.new(), {:event_store, :projection, :position}, fn repo, _changes ->
      from(position in ProjectionPosition,
        where: position.id == ^position_id and position.last_seen == ^from
      )
      |> repo.update_all(set: [last_seen: to])
      |> case do
        {1, _} -> {:ok, to}
        {0, _} -> {:error, :moved}
      end
    end)
  end

  defp handle(repo, projection, event) do
    case Multi.new() |> projection.handle.(projection.decode.(event)) |> repo.transaction() do
      {:ok, changes} -> {:ok, changes}
      {:error, step, reason, _changes} -> {:error, {step, reason}}
    end
  end

  defp last_seen(state) do
    Repo.one!(
      from(position in ProjectionPosition,
        where: position.id == ^state.position_id,
        select: position.last_seen
      )
    )
  end

  defp fail(state, events, reason) do
    %{projection: projection} = state

    Logger.error(
      "Projection #{projection.name} of partition #{projection.partition} failed on events " <>
        "#{List.first(events).event_number}..#{List.last(events).event_number}: #{reason}"
    )

    failures = state.failures + 1
    state = schedule(cancel(state), min(100 * 2 ** (failures - 1), @max_backoff))
    %{state | failures: failures}
  end

  defp reply_waiters(state) do
    {handled, waiting} = Enum.split_with(state.waiters, fn {pos, _} -> pos <= state.last_seen end)
    Enum.each(handled, fn {_position, from} -> GenServer.reply(from, :ok) end)
    %{state | waiters: waiting}
  end

  defp schedule(state, :infinity), do: state

  defp schedule(%{timer: nil} = state, interval),
    do: %{state | timer: Process.send_after(self(), :tick, interval)}

  defp schedule(state, _interval), do: state

  defp cancel(%{timer: nil} = state), do: state

  defp cancel(state) do
    Process.cancel_timer(state.timer)
    %{state | timer: nil}
  end
end
