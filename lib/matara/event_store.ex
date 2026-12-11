defmodule Matara.EventStore do
  @moduledoc """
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
  `Matara.EventStore.Aggregate` describes. `execute/4` writes the projections
  it is given and the append in one transaction, with the append last. On a
  version conflict it decides again on the rebuilt aggregate, up to the
  `:attempts` it is given.

  A subscriber follows a partition in the background and handles each of its
  events once, keeping its place in a subscription. It is described by a
  `Matara.EventStore.Subscriber` and started under the application's
  supervision tree. A projection that runs in the background is a subscriber.
  `await_subscriber/4` waits until it has handled an event. A subscriber may
  skip an event it keeps failing on; `skipped_events/1`,
  `retry_skipped_event/2` and `discard_skipped_event/2` deal with those.
  """

  alias Matara.EventStore.Aggregate
  alias Matara.EventStore.SkippedEvents
  alias Matara.EventStore.Streams
  alias Matara.EventStore.Subscriber

  defdelegate create_partition(partition), to: Streams
  defdelegate append(stream_name, expected, events, opts), to: Streams
  defdelegate append_multi(multi, stream_name, expected, events, opts), to: Streams
  defdelegate link(stream_name, expected, event_ids, opts), to: Streams
  defdelegate read(stream_name, from_version \\ 0, count \\ 1000), to: Streams
  defdelegate stream(stream_name, from_version \\ 0, batch_size \\ 1000), to: Streams
  defdelegate delete_stream(stream_name, expected), to: Streams
  defdelegate rebuild(stream_name, aggregate), to: Aggregate
  defdelegate execute(stream_name, aggregate, action, opts), to: Aggregate

  defdelegate await_subscriber(subscriber, stream_name, stream_version, timeout \\ 5_000),
    to: Subscriber,
    as: :await

  defdelegate skipped_events(subscriber), to: SkippedEvents, as: :list
  defdelegate retry_skipped_event(subscriber, event_number), to: SkippedEvents, as: :retry
  defdelegate discard_skipped_event(subscriber, event_number), to: SkippedEvents, as: :discard
end
