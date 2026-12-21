defmodule EventSourcing.SubscriberServer do
  @moduledoc false
  use GenServer

  import Ecto.Query

  alias Ecto.Multi
  alias EventSourcing.EventHandler
  alias EventSourcing.Projection
  alias EventSourcing.SkippedEvent
  alias EventSourcing.Streams
  alias EventSourcing.SubscriberSupervisor
  alias EventSourcing.Subscription

  require Logger

  @max_backoff 30_000

  def child_spec(store, %type{} = subscriber, opts) when type in [Projection, EventHandler] do
    %{
      id: {store, subscriber.partition, subscriber.name},
      start: {__MODULE__, :start_link, [store, subscriber, opts]}
    }
  end

  def start_link(store, subscriber, opts) do
    owner = opts |> Keyword.get(:callers, []) |> List.last()
    registered = Keyword.get(opts, :registered_as, subscriber.name)
    key = {subscriber.partition, registered, owner}
    name = {:via, Registry, {SubscriberSupervisor.registry(store), key}}
    GenServer.start_link(__MODULE__, {store, subscriber, opts}, name: name)
  end

  def await(store, subscriber, stream_name, stream_version, timeout) do
    case whereis(store, subscriber) do
      nil -> {:error, :subscriber_not_running}
      pid -> GenServer.call(pid, {:await, stream_name, stream_version}, timeout)
    end
  catch
    :exit, {:noproc, _call} -> {:error, :subscriber_not_running}
    :exit, {:timeout, _call} -> {:error, :timeout}
  end

  defp whereis(store, subscriber) do
    registry = SubscriberSupervisor.registry(store)

    Enum.find_value([self() | Process.get(:"$callers", [])] ++ [nil], fn owner ->
      case Registry.lookup(registry, {subscriber.partition, subscriber.name, owner}) do
        [{pid, _value}] -> pid
        [] -> nil
      end
    end)
  end

  @impl true
  def init({store, subscriber, opts}) do
    repo = store.repo()
    if callers = opts[:callers], do: Process.put(:"$callers", callers)

    case Streams.partition_id(repo, subscriber.partition) do
      {:ok, partition_id} ->
        subscription = subscription(repo, subscriber, partition_id)

        if Keyword.get(opts, :listen, true) do
          Postgrex.Notifications.listen(
            SubscriberSupervisor.notifications(store),
            Streams.channel()
          )
        end

        state = %{
          repo: repo,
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

  defp subscription(repo, subscriber, partition_id) do
    case repo.get_by(Subscription, partition_stream_id: partition_id, name: subscriber.name) do
      nil ->
        repo.insert_all(
          Subscription,
          [
            %{
              partition_stream_id: partition_id,
              name: subscriber.name,
              last_seen: start(repo, subscriber.start_from, partition_id)
            }
          ],
          on_conflict: :nothing,
          conflict_target: [:partition_stream_id, :name]
        )

        repo.get_by!(Subscription, partition_stream_id: partition_id, name: subscriber.name)

      subscription ->
        subscription
    end
  end

  defp start(_repo, :origin, _partition_id), do: 0
  defp start(repo, :current, partition_id), do: Streams.partition_version(repo, partition_id)

  @impl true
  def handle_continue(:catch_up, state), do: {:noreply, catch_up(state)}

  @impl true
  def handle_call({:await, stream_name, stream_version}, from, state) do
    case Streams.partition_position(state.repo, state.partition_id, stream_name, stream_version) do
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
    events = Streams.read_partition(state.repo, state.partition_id, state.last_seen + 1, limit)

    deliver(state, events, events != [] and length(events) == limit)
  end

  defp deliver(state, [], false), do: schedule(state, state.poll_interval)
  defp deliver(state, [], true), do: read(state)

  defp deliver(%{subscriber: %EventHandler{}} = state, [event | rest], more?) do
    case handle_event(state, event) do
      {:ok, position} -> state |> acknowledged(position) |> deliver(rest, more?)
      {:error, :moved} -> catch_up_from_checkpoint(state)
      {:error, reason} -> fail(state, [event], reason)
    end
  end

  defp deliver(%{subscriber: %Projection{} = projection} = state, events, more?) do
    case commit(state, events) do
      {:ok, position, handled} ->
        Projection.after_commit(projection, handled)
        state |> acknowledged(position) |> deliver([], more?)

      {:error, :moved} ->
        catch_up_from_checkpoint(state)

      {:error, reason} ->
        fail(state, events, reason)
    end
  end

  defp handle_event(state, event) do
    case EventHandler.handle(state.subscriber, event) do
      :ok -> advance(state.repo, state.subscription_id, state.last_seen, event.event_number)
      {:error, reason} -> {:error, inspect(reason)}
      {:error, step, reason, _changes} -> {:error, "step #{inspect(step)}: #{inspect(reason)}"}
    end
  catch
    kind, reason -> {:error, Exception.format(kind, reason, __STACKTRACE__)}
  end

  defp acknowledged(state, position),
    do: reply_waiters(%{state | last_seen: position, failures: 0})

  defp catch_up_from_checkpoint(state), do: state |> acknowledged(last_seen(state)) |> read()

  defp commit(state, events) do
    %{subscriber: projection, subscription_id: subscription_id, last_seen: last_seen} = state
    last = List.last(events).event_number

    events
    |> Enum.reduce(move_position(subscription_id, last_seen, last), fn event, multi ->
      Multi.run(multi, {:event_store, :projection, event.event_number}, fn repo, _changes ->
        Projection.project(repo, projection, event)
      end)
    end)
    |> state.repo.transaction()
    |> case do
      {:ok, changes} ->
        {:ok, last, Enum.map(events, &changes[{:event_store, :projection, &1.event_number}])}

      {:error, {:event_store, :subscriber, :position}, :moved, _changes} ->
        {:error, :moved}

      {:error, step, reason, _changes} ->
        {:error, "step #{inspect(step)}: #{inspect(reason)}"}
    end
  catch
    kind, reason -> {:error, Exception.format(kind, reason, __STACKTRACE__)}
  end

  defp move_position(subscription_id, from, to) do
    Multi.run(Multi.new(), {:event_store, :subscriber, :position}, fn repo, _changes ->
      advance(repo, subscription_id, from, to)
    end)
  end

  defp advance(repo, subscription_id, from, to) do
    from(subscription in Subscription,
      where: subscription.id == ^subscription_id and subscription.last_seen == ^from
    )
    |> repo.update_all(set: [last_seen: to])
    |> case do
      {1, _} -> {:ok, to}
      {0, _} -> {:error, :moved}
    end
  end

  defp last_seen(state) do
    state.repo.one!(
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
    |> state.repo.transaction()
    |> case do
      {:ok, _changes} ->
        Logger.error(
          "Subscriber #{subscriber.name} of partition #{subscriber.partition} skipped event " <>
            "#{event.event_number} after #{failures} failures: #{reason}"
        )

        state |> acknowledged(event.event_number) |> read()

      {:error, {:event_store, :subscriber, :position}, :moved, _changes} ->
        catch_up_from_checkpoint(state)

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
