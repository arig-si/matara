defmodule Matara.EventStore.EventData do
  @moduledoc """
  An event to append. `event_type` is a stable name such as `"order.placed"`,
  never a module name. `event_version` is the schema version of `data`.
  """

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
