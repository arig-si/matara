defmodule EventSourcing.RecordedEvent do
  @moduledoc "A stored event with positions in both its original stream and the stream being read."

  defstruct [
    :event_id,
    :event_number,
    :event_type,
    :event_version,
    :data,
    :metadata,
    :stream_name,
    :stream_version,
    :causation_id,
    :correlation_id,
    :created_at
  ]
end
