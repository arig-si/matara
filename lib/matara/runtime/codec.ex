defmodule Matara.Runtime.Codec do
  @moduledoc false

  alias EventSourcing.EventData
  alias EventSourcing.RecordedEvent
  alias Matara.Runtime.Events.CrashesCounted
  alias Matara.Runtime.Events.NotResponding
  alias Matara.Runtime.Events.NotRespondingForgotten
  alias Matara.Runtime.Events.RunDecided
  alias Matara.Runtime.Events.RunsBlocked
  alias Matara.Runtime.Events.RunsUnblocked

  @modules %{
    "runs.blocked" => RunsBlocked,
    "runs.unblocked" => RunsUnblocked,
    "runs.crashes_counted" => CrashesCounted,
    "runs.not_responding" => NotResponding,
    "runs.not_responding_forgotten" => NotRespondingForgotten,
    "runs.run_decided" => RunDecided
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  @retired_events [
    "runner.held",
    "runner.retried",
    "runner.blocked",
    "runner.unblocked",
    "runner.crashes_counted",
    "runner.not_responding",
    "runner.silences_forgotten",
    "runner.run_decided"
  ]

  def encode(%module{} = event),
    do: %EventData{event_type: Map.fetch!(@types, module), data: Ecto.embedded_dump(event, :json)}

  def decode(%RecordedEvent{event_type: type}) when type in @retired_events, do: :retired

  def decode(%RecordedEvent{event_type: type, data: data}),
    do: Ecto.embedded_load(Map.fetch!(@modules, type), data, :json)
end
