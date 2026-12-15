defmodule EventSourcing.EventStore do
  @moduledoc """
  A PostgreSQL event store backed by an Ecto repo.

      defmodule MyApp.EventStore do
        use EventSourcing.EventStore, repo: MyApp.Repo
      end

  Start the store after its repo and before its subscribers in the supervision
  tree. Each store has its own subscriber registry and notification connection.

  Every stream belongs to one partition, a bounded context such as `"billing"`.
  A context gets its partition's id once from `create_partition/1` and passes it
  as `:partition_id` to every append; a stream keeps the partition it was created
  in. Each partition has a stream, `"$all:billing"`, whose version orders that
  partition's events. Partitions have no order relative to each other. One
  transaction appends to one partition; contexts talk only through explicit
  integration events.

  Every append checks the stream's expected version: a non-negative integer,
  `:any`, `:no_stream` or `:stream_exists`. A mismatch returns
  `{:error, :wrong_expected_version}`. `append_multi/5` adds an append to an
  `Ecto.Multi`; put inline projection steps before it, so the partition lock is
  taken last and held briefly.

  `rebuild/2` and `execute/4` build an aggregate on a stream, as
  `EventSourcing.Aggregate` describes. `execute/4` writes the projections
  it is given and the append in one transaction, with the append last. On a
  version conflict it decides again on the rebuilt aggregate, up to the
  `:attempts` it is given.

  A subscriber follows a partition in the background and handles each of its
  events once, keeping its place in a subscription. It is described by a
  `EventSourcing.Subscriber` and started under the application's
  supervision tree. A projection that runs in the background is a subscriber.
  `await_subscriber/4` waits until it has handled an event. A subscriber may
  skip an event it keeps failing on; `skipped_events/1`,
  `retry_skipped_event/2` and `discard_skipped_event/2` deal with those.
  """

  alias EventSourcing.Aggregate
  alias EventSourcing.SkippedEvents
  alias EventSourcing.Streams
  alias EventSourcing.Subscriber
  alias EventSourcing.SubscriberServer

  defmacro __using__(opts) do
    quote do
      def repo, do: unquote(Keyword.fetch!(opts, :repo))

      def child_spec(_opts) do
        Supervisor.child_spec({EventSourcing.Supervisor, __MODULE__}, id: __MODULE__)
      end

      def create_partition(partition), do: Streams.create_partition(repo(), partition)

      def append(stream_name, expected, events, opts),
        do: Streams.append(repo(), stream_name, expected, events, opts)

      defdelegate append_multi(multi, stream_name, expected, events, opts), to: Streams

      def link(stream_name, expected, event_ids, opts),
        do: Streams.link(repo(), stream_name, expected, event_ids, opts)

      def read(stream_name, from_version \\ 0, count \\ 1000),
        do: Streams.read(repo(), stream_name, from_version, count)

      def stream(stream_name, from_version \\ 0, batch_size \\ 1000),
        do: Streams.stream(repo(), stream_name, from_version, batch_size)

      def delete_stream(stream_name, expected),
        do: Streams.delete_stream(repo(), stream_name, expected)

      def rebuild(stream_name, aggregate), do: Aggregate.rebuild(repo(), stream_name, aggregate)

      def execute(stream_name, aggregate, action, opts),
        do: Aggregate.execute(repo(), stream_name, aggregate, action, opts)

      def subscriber_spec(subscriber, opts \\ []),
        do: Subscriber.child_spec(__MODULE__, subscriber, opts)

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
