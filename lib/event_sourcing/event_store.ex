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

      def child_spec(_opts) do
        Supervisor.child_spec({EventSourcing.Supervisor, __MODULE__}, id: __MODULE__)
      end

      def create_partition(partition), do: Streams.create_partition(repo(), partition)

      def read(stream_name, from_version \\ 0, count \\ 1000),
        do: Streams.read(repo(), stream_name, from_version, count)

      def read_partition_at(partition, positions),
        do: Streams.read_partition_at(repo(), partition, positions)

      def stream(stream_name, from_version \\ 0, batch_size \\ 1000),
        do: Streams.stream(repo(), stream_name, from_version, batch_size)

      def rebuild(stream_name, aggregate),
        do: Aggregate.replay(aggregate, stream(stream_name), {aggregate.initial, 0})

      def execute(stream_name, aggregate, action, opts),
        do: AggregateSupervisor.execute(__MODULE__, stream_name, aggregate, action, opts)

      def subscriber_spec(subscriber, opts \\ []),
        do: SubscriberServer.child_spec(__MODULE__, subscriber, opts)

      def await_subscriber(subscriber, stream_name, stream_version, timeout \\ 5_000),
        do: SubscriberServer.await(__MODULE__, subscriber, stream_name, stream_version, timeout)

      def skipped_events(subscriber), do: SkippedEvents.list(repo(), subscriber)

      def retry_skipped_event(subscriber, event_number),
        do: SkippedEvents.retry(repo(), subscriber, event_number)

      def discard_skipped_event(subscriber, event_number),
        do: SkippedEvents.discard(repo(), subscriber, event_number)
    end
  end
end
