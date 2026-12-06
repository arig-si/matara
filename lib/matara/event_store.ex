defmodule Matara.EventStore do
  @moduledoc """
  An append-only event store in Postgres.

  Every stream belongs to one partition, a bounded context such as `"billing"`,
  given as the `:partition` option when the stream is created and never changed.
  Each partition has a stream, `"$all:billing"`, whose version orders that
  partition's events. Partitions have no order relative to each other. One
  transaction appends to one partition; contexts talk only through explicit
  integration events.

  Every append checks the stream's expected version: a non-negative integer,
  `:any`, `:no_stream` or `:stream_exists`. A mismatch returns
  `{:error, :wrong_expected_version}`. `append_multi/5` adds an append to an
  `Ecto.Multi`; put inline projection steps before it, so the partition lock is
  taken last and held briefly.

  A subscriber receives `{:events, [RecordedEvent.t()]}` and calls `ack/2` with
  the `event_number` of the last event it handled before the next batch comes.
  A consumer of several partitions keeps one subscription per partition.
  """

  alias Matara.EventStore.{Streams, Subscriptions}

  defdelegate append(stream_name, expected, events, opts), to: Streams
  defdelegate append_multi(multi, stream_name, expected, events, opts), to: Streams
  defdelegate link(stream_name, expected, event_ids, opts), to: Streams
  defdelegate read(stream_name, from_version \\ 0, count \\ 1000), to: Streams
  defdelegate stream(stream_name, from_version \\ 0, batch_size \\ 1000), to: Streams
  defdelegate delete_stream(stream_name, expected), to: Streams
  defdelegate subscribe(name, stream_name, opts \\ []), to: Subscriptions
  defdelegate ack(name, version), to: Subscriptions
end
