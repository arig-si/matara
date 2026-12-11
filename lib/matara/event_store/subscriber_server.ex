defmodule Matara.EventStore.SubscriberServer do
  @moduledoc false
  use GenServer

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.EventStore.SkippedEvent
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

    case Streams.partition_id(subscriber.partition) do
      {:ok, partition_id} ->
        subscription = subscription(subscriber, partition_id)

        if Keyword.get(opts, :listen, true),
          do: Postgrex.Notifications.listen(@notifications, Streams.channel())

        state = %{
          subscriber: subscriber,
          partition_id: partition_id,
          subscription_id: subscription.id,
          last_seen: subscription.last_seen,
          waiters: [],
          failures: 0,
          one_by_one_until: 0,
          timer: nil,
          batch_size: Keyword.get(opts, :batch_size, 100),
          poll_interval: Keyword.get(opts, :poll_interval, 5_000)
        }

        {:ok, state, {:continue, :catch_up}}

      {:error, :partition_not_found} ->
        {:stop, {:partition_not_found, subscriber.partition}}
    end
  end

  defp subscription(subscriber, partition_id) do
    case Repo.get_by(Subscription, partition_stream_id: partition_id, name: subscriber.name) do
      nil ->
        Repo.insert_all(
          Subscription,
          [
            %{
              partition_stream_id: partition_id,
              name: subscriber.name,
              last_seen: start(subscriber.start_from, partition_id)
            }
          ],
          on_conflict: :nothing,
          conflict_target: [:partition_stream_id, :name]
        )

        Repo.get_by!(Subscription, partition_stream_id: partition_id, name: subscriber.name)

      subscription ->
        subscription
    end
  end

  defp start(:origin, _partition_id), do: 0
  defp start(:current, partition_id), do: Streams.partition_version(partition_id)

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
    limit = if state.last_seen < state.one_by_one_until, do: 1, else: state.batch_size
    events = Streams.read_partition(state.partition_id, state.last_seen + 1, limit)

    case events do
      [] ->
        schedule(state, state.poll_interval)

      events ->
        case commit(state, events) do
          {:ok, last_seen, handled} ->
            after_commit(state.subscriber, handled)

            %{state | last_seen: last_seen, failures: 0}
            |> reply_waiters()
            |> read_more(length(events), limit)

          {:moved, last_seen} ->
            %{state | last_seen: last_seen, failures: 0} |> reply_waiters() |> read()

          {:error, reason} ->
            fail(state, events, reason)
        end
    end
  end

  defp read_more(state, count, limit) when count < limit, do: schedule(state, state.poll_interval)

  defp read_more(state, _count, _limit), do: read(state)

  defp commit(state, events) do
    %{subscriber: subscriber, subscription_id: subscription_id, last_seen: last_seen} = state
    last = List.last(events).event_number

    events
    |> Enum.reduce(move_position(subscription_id, last_seen, last), fn event, multi ->
      Multi.run(multi, {:event_store, :subscriber, event.event_number}, fn repo, _changes ->
        Subscriber.handle_event(repo, subscriber, event)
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

  defp after_commit(subscriber, handled), do: Subscriber.after_commit(subscriber, handled)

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

  defp last_seen(state) do
    Repo.one!(
      from(subscription in Subscription,
        where: subscription.id == ^state.subscription_id,
        select: subscription.last_seen
      )
    )
  end

  defp fail(state, [event], reason) when state.failures + 1 >= state.subscriber.max_failures,
    do: skip(state, event, reason, state.failures + 1)

  defp fail(state, events, reason) do
    %{subscriber: subscriber} = state

    Logger.error(
      "Subscriber #{subscriber.name} of partition #{subscriber.partition} failed on events " <>
        "#{List.first(events).event_number}..#{List.last(events).event_number}: #{reason}"
    )

    back_off(%{
      state
      | failures: state.failures + 1,
        one_by_one_until: max(state.one_by_one_until, List.last(events).event_number)
    })
  end

  defp skip(state, event, reason, failures) do
    %{subscriber: subscriber} = state

    state.subscription_id
    |> move_position(state.last_seen, event.event_number)
    |> Multi.insert(:skipped, %SkippedEvent{
      subscription_id: state.subscription_id,
      event_number: event.event_number,
      error: reason,
      failures: failures
    })
    |> Repo.transaction()
    |> case do
      {:ok, _changes} ->
        Logger.error(
          "Subscriber #{subscriber.name} of partition #{subscriber.partition} skipped event " <>
            "#{event.event_number} after #{failures} failures: #{reason}"
        )

        %{state | last_seen: event.event_number, failures: 0} |> reply_waiters() |> read()

      {:error, {:event_store, :subscriber, :position}, :moved, _changes} ->
        %{state | last_seen: last_seen(state), failures: 0} |> reply_waiters() |> read()

      {:error, step, error, _changes} ->
        Logger.error(
          "Subscriber #{subscriber.name} of partition #{subscriber.partition} could not skip " <>
            "event #{event.event_number}: step #{inspect(step)}: #{inspect(error)}"
        )

        back_off(state)
    end
  end

  defp back_off(state),
    do: schedule(cancel(state), min(100 * 2 ** max(state.failures - 1, 0), @max_backoff))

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
