defmodule Matara.EventStore.SubscriptionServer do
  use GenServer, restart: :temporary

  import Ecto.Query

  alias Matara.EventStore.{Streams, Subscription}
  alias Matara.Repo

  @notifications Matara.EventStore.Notifications

  def start_link({name, stream_name, opts}) do
    GenServer.start_link(__MODULE__, {name, stream_name, opts},
      name: {:via, Registry, {Matara.EventStore.Subscriptions.registry(), name}}
    )
  end

  @impl true
  def init({name, stream_name, opts}) do
    subscriber = Keyword.fetch!(opts, :subscriber)
    Process.monitor(subscriber)
    Postgrex.Notifications.listen(@notifications, Streams.channel())

    Repo.insert_all(Subscription, [%{name: name, stream_name: stream_name}],
      on_conflict: :nothing,
      conflict_target: [:stream_name, :name]
    )

    last_seen =
      Repo.one!(
        from(subscription in Subscription,
          where: subscription.stream_name == ^stream_name and subscription.name == ^name,
          select: subscription.last_seen
        )
      )

    state = %{
      name: name,
      stream_name: stream_name,
      subscriber: subscriber,
      last_seen: last_seen,
      in_flight: nil,
      batch_size: Keyword.get(opts, :batch_size, 100),
      poll_interval: Keyword.get(opts, :poll_interval, 5_000),
      timer: nil
    }

    {:ok, state, {:continue, :fetch}}
  end

  @impl true
  def handle_continue(:fetch, state), do: {:noreply, fetch(state)}

  @impl true
  def handle_call({:ack, version}, _from, state) when version > state.last_seen do
    from(subscription in Subscription,
      where: subscription.stream_name == ^state.stream_name and subscription.name == ^state.name
    )
    |> Repo.update_all(set: [last_seen: version])

    state = %{state | last_seen: version}

    if state.in_flight && version >= state.in_flight,
      do: {:reply, :ok, %{state | in_flight: nil}, {:continue, :fetch}},
      else: {:reply, :ok, state}
  end

  def handle_call({:ack, _version}, _from, state), do: {:reply, :ok, state}

  @impl true
  def handle_info({:notification, _pid, _ref, _channel, _payload}, state),
    do: {:noreply, fetch(state)}

  def handle_info(:poll, state), do: {:noreply, fetch(%{state | timer: nil})}

  def handle_info({:DOWN, _ref, :process, pid, _reason}, %{subscriber: pid} = state),
    do: {:stop, :normal, state}

  defp fetch(%{in_flight: in_flight} = state) when in_flight != nil, do: state

  defp fetch(state) do
    {:ok, events} = Streams.read(state.stream_name, state.last_seen + 1, state.batch_size)

    case events do
      [] ->
        schedule_poll(state)

      events ->
        send(state.subscriber, {:events, events})
        %{state | in_flight: List.last(events).event_number}
    end
  end

  defp schedule_poll(%{timer: nil} = state),
    do: %{state | timer: Process.send_after(self(), :poll, state.poll_interval)}

  defp schedule_poll(state), do: state
end
