defmodule Matara.Execution.Codec do
  @moduledoc false

  alias EventSourcing.EventData
  alias EventSourcing.RecordedEvent
  alias Matara.Execution.Events.MessageWritten
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionLost
  alias Matara.Execution.Events.SessionResumed
  alias Matara.Execution.Events.SessionRunning
  alias Matara.Execution.Events.SessionStarted

  @modules %{
    "session.started" => SessionStarted,
    "session.resumed" => SessionResumed,
    "session.running" => SessionRunning,
    "session.message_written" => MessageWritten,
    "session.idle" => SessionIdle,
    "session.lost" => SessionLost
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  def encode(%module{} = event),
    do: %EventData{event_type: Map.fetch!(@types, module), data: Ecto.embedded_dump(event, :json)}

  def decode(%RecordedEvent{event_type: type, data: data}),
    do: Ecto.embedded_load(Map.fetch!(@modules, type), data, :json)
end
