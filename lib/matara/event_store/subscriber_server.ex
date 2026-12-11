defmodule Matara.EventStore.SubscriberServer do
  @moduledoc false
  use GenServer

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.Streams
  alias Matara.EventStore.Subscriber
  alias Matara.EventStore.Subscription
  alias Matara.Repo

  require Logger

  @notifications Matara.EventStore.Notifications
  @max_backoff 30_000

  def start_link({%Subscriber{} = subscriber, opts}),
    do: GenServer.start_link(__MODULE__, {subscriber, opts}, name: name(subscriber))

  def await(%Subscriber{} = subscriber, stream_name, stream_version, timeout \\ 5_000) do
    GenServer.call(name(subscriber), {:await, stream_name, stream_version}, timeout)
  catch
    :exit, {:noproc, _call} -> {:error, :subscriber_not_running}
    :exit, {:timeout, _call} -> {:error, :timeout}
  end

  defp name(subscriber),
    do: {:via, Registry, {Subscriber.registry(), {subscriber.partition, subscriber.name}}}

  @impl true
  def init({subscriber, opts}) do
    if callers = opts[:callers], do: Process.put(:"$callers", callers)
    {:ok, partition_id} = Streams.create_partition(subscriber.partition)

    Repo.insert_all(
      Subscription,
      [%{partition_stream_id: partition_id, name: subscriber.name}],
      on_conflict: :nothing,
      conflict_target: [:partition_stream_id, :name]
    )

    subscription =
      Repo.get_by!(Subscription, partition_stream_id: partition_id, name: subscriber.name)

    if Keyword.get(opts, :listen, true),
      do: Postgrex.Notifications.listen(@notifications, Streams.channel())

    state = %{
      subscriber: subscriber,
      partition_id: partition_id,
      subscription_id: subscription.id,
      last_seen: subscription.last_seen,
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
      Streams.read_partition(state.partition_id, state.last_seen + 1, state.batch_size)

    case events do
      [] ->
        schedule(state, state.poll_interval)

      events ->
        case commit(state, events) do
          {:ok, last_seen, handled} ->
            after_commit(state.subscriber, handled)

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
    %{subscriber: subscriber, subscription_id: subscription_id, last_seen: last_seen} = state
    last = List.last(events).event_number

    events
    |> Enum.reduce(move_position(subscription_id, last_seen, last), fn event, multi ->
      Multi.run(multi, {:event_store, :subscriber, event.event_number}, fn repo, _changes ->
        handle(repo, subscriber, event)
      end)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, changes} ->
        {:ok, last, Enum.map(events, &changes[{:event_store, :subscriber, &1.event_number}])}

      {:error, {:event_store, :subscriber, :position}, :moved, _changes} ->
        {:moved, last_seen(state)}

      {:error, step, reason, _changes} ->
        {:error, "step #{inspect(step)}: #{inspect(reason)}"}
    end
  catch
    kind, reason -> {:error, Exception.format(kind, reason, __STACKTRACE__)}
  end

  defp after_commit(%Subscriber{after_commit: nil}, _handled), do: :ok
  defp after_commit(%Subscriber{after_commit: fun}, handled), do: Enum.each(handled, fun)

  defp move_position(subscription_id, from, to) do
    Multi.run(Multi.new(), {:event_store, :subscriber, :position}, fn repo, _changes ->
      from(subscription in Subscription,
        where: subscription.id == ^subscription_id and subscription.last_seen == ^from
      )
      |> repo.update_all(set: [last_seen: to])
      |> case do
        {1, _} -> {:ok, to}
        {0, _} -> {:error, :moved}
      end
    end)
  end

  defp handle(repo, subscriber, event) do
    case Multi.new() |> subscriber.handle.(subscriber.decode.(event)) |> repo.transaction() do
      {:ok, changes} -> {:ok, changes}
      {:error, step, reason, _changes} -> {:error, {step, reason}}
    end
  end

  defp last_seen(state) do
    Repo.one!(
      from(subscription in Subscription,
        where: subscription.id == ^state.subscription_id,
        select: subscription.last_seen
      )
    )
  end

  defp fail(state, events, reason) do
    %{subscriber: subscriber} = state

    Logger.error(
      "Subscriber #{subscriber.name} of partition #{subscriber.partition} failed on events " <>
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
