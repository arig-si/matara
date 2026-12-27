defmodule EventSourcing.EventStore do
  @moduledoc "A PostgreSQL event store backed by an Ecto repo."

  alias EventSourcing.Aggregate
  alias EventSourcing.AggregateSupervisor
  alias EventSourcing.SkippedEvents
  alias EventSourcing.Streams
  alias EventSourcing.SubscriberServer

  defmacro __using__(opts) do
    quote do
      def repo, do: unquote(Keyword.fetch!(opts, :repo))

      def aggregate_registry,
        do: unquote(Keyword.get(opts, :aggregate_registry, EventSourcing.AggregateRegistry.Local))

      def child_spec(_opts), do: unquote(__MODULE__).child_spec(__MODULE__)

      def create_partition(partition),
        do: unquote(__MODULE__).create_partition(__MODULE__, partition)

      def read(stream_name, from_version \\ 0, count \\ 1000),
        do: unquote(__MODULE__).read(__MODULE__, stream_name, from_version, count)

      def stream(stream_name, from_version \\ 0, batch_size \\ 1000),
        do: unquote(__MODULE__).stream(__MODULE__, stream_name, from_version, batch_size)

      def rebuild(stream_name, aggregate),
        do: unquote(__MODULE__).rebuild(__MODULE__, stream_name, aggregate)

      def append(stream_name, expected_version, events, opts),
        do: unquote(__MODULE__).append(stream_name, expected_version, events, opts)

      def execute(stream_name, aggregate, action, opts),
        do: unquote(__MODULE__).execute(__MODULE__, stream_name, aggregate, action, opts)

      def subscriber_spec(subscriber, opts \\ []),
        do: unquote(__MODULE__).subscriber_spec(__MODULE__, subscriber, opts)

      def await_subscriber(subscriber, stream_name, stream_version, timeout \\ 5_000) do
        unquote(__MODULE__).await_subscriber(
          __MODULE__,
          subscriber,
          stream_name,
          stream_version,
          timeout
        )
      end

      def run_subscriber(subscriber),
        do: unquote(__MODULE__).run_subscriber(__MODULE__, subscriber)

      def skipped_events(subscriber),
        do: unquote(__MODULE__).skipped_events(__MODULE__, subscriber)

      def retry_skipped_event(subscriber, event_number),
        do: unquote(__MODULE__).retry_skipped_event(__MODULE__, subscriber, event_number)

      def discard_skipped_event(subscriber, event_number),
        do: unquote(__MODULE__).discard_skipped_event(__MODULE__, subscriber, event_number)
    end
  end

  def child_spec(store), do: Supervisor.child_spec({EventSourcing.Supervisor, store}, id: store)

  def create_partition(store, partition), do: Streams.create_partition(store.repo(), partition)

  def read(store, stream_name, from_version, count),
    do: Streams.read(store.repo(), stream_name, from_version, count)

  def stream(store, stream_name, from_version, batch_size),
    do: Streams.stream(store.repo(), stream_name, from_version, batch_size)

  def rebuild(store, stream_name, aggregate),
    do: Aggregate.replay(aggregate, store.stream(stream_name), {aggregate.initial, 0})

  defdelegate append(stream_name, expected_version, events, opts), to: Streams

  defdelegate execute(store, stream_name, aggregate, action, opts), to: AggregateSupervisor

  defdelegate subscriber_spec(store, subscriber, opts), to: SubscriberServer, as: :child_spec

  defdelegate await_subscriber(store, subscriber, stream_name, stream_version, timeout),
    to: SubscriberServer,
    as: :await

  defdelegate run_subscriber(store, subscriber), to: SubscriberServer, as: :run

  def skipped_events(store, subscriber), do: SkippedEvents.list(store.repo(), subscriber)

  def retry_skipped_event(store, subscriber, event_number),
    do: SkippedEvents.retry(store.repo(), subscriber, event_number)

  def discard_skipped_event(store, subscriber, event_number),
    do: SkippedEvents.discard(store.repo(), subscriber, event_number)
end
