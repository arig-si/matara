defmodule EventSourcing.EventData do
  @moduledoc "An encoded event with a stable type name and a payload schema version."

  @enforce_keys [:event_type, :data]
  defstruct [
    :event_type,
    :data,
    :causation_id,
    :correlation_id,
    event_version: 1,
    metadata: %{}
  ]
end
