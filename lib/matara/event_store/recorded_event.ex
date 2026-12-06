defmodule Matara.EventStore.RecordedEvent do
  @moduledoc """
  An event read from a stream. `stream_name` and `stream_version` name the
  stream the event was first written to. `event_number` is its position in
  the stream that was read, the version a subscriber acknowledges.
  `partition_position` is its position in its partition, such as `"$all:billing"`.
  """

  defstruct [
    :event_id,
    :event_number,
    :event_type,
    :event_version,
    :data,
    :metadata,
    :stream_name,
    :stream_version,
    :partition_position,
    :causation_id,
    :correlation_id,
    :created_at
  ]
end
