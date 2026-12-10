defmodule Matara.EventStore.SubscriptionServer do
  @moduledoc false
  use GenServer, restart: :temporary

  import Ecto.Query

  alias Matara.EventStore.Streams
  alias Matara.EventStore.Subscription
  alias Matara.Repo

  @notifications Matara.EventStore.Notifications

  def start_link({subscription_name, partition_id, opts}) do
    GenServer.start_link(__MODULE__, {subscription_name, partition_id, opts},
      name:
        {:via, Registry,
         {Matara.EventStore.Subscriptions.registry(), {partition_id, subscription_name}}}
    )
  end

  @impl true
  def init({subscription_name, partition_id, opts}) do
    stream_name = Keyword.get(opts, :stream)

    Repo.insert_all(
      Subscription,
      [%{partition_stream_id: partition_id, name: subscription_name, stream_name: stream_name}],
      on_conflict: :nothing,
      conflict_target: [:partition_stream_id, :name]
    )

    subscription =
      Repo.get_by!(Subscription, partition_stream_id: partition_id, name: subscription_name)

    if subscription.stream_name == stream_name do
      subscriber = Keyword.fetch!(opts, :subscriber)
      Process.monitor(subscriber)
      Postgrex.Notifications.listen(@notifications, Streams.channel())

      state = %{
        subscription: subscription,
        subscriber: subscriber,
        in_flight: nil,
        batch_size: Keyword.get(opts, :batch_size, 100),
        poll_interval: Keyword.get(opts, :poll_interval, 5_000),
        timer: nil
      }

      {:ok, state, {:continue, :fetch}}
    else
      {:stop, :subscribed_to_another_stream}
    end
  end

  @impl true
  def handle_continue(:fetch, state), do: {:noreply, fetch(state)}

  @impl true
  def handle_call({:ack, version}, _from, %{subscription: subscription} = state)
      when version > subscription.last_seen do
    Repo.update_all(from(row in Subscription, where: row.id == ^subscription.id),
      set: [last_seen: version]
    )

    state = %{state | subscription: %{subscription | last_seen: version}}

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

  defp fetch(%{subscription: subscription} = state) do
    events =
      Streams.read_subscription(
        subscription.partition_stream_id,
        subscription.stream_name,
        subscription.last_seen + 1,
        state.batch_size
      )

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
