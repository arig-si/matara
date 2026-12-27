defmodule Matara.Execution.Codec do
  @moduledoc false

  alias EventSourcing.EventData
  alias EventSourcing.RecordedEvent
  alias Matara.Execution.Events.CostReported
  alias Matara.Execution.Events.SessionBusy
  alias Matara.Execution.Events.SessionClosed
  alias Matara.Execution.Events.SessionIdle
  alias Matara.Execution.Events.SessionOpened
  alias Matara.Execution.Events.TextWritten
  alias Matara.Execution.Events.WorkbenchPlaced
  alias Matara.Execution.Events.WorkbenchWaitStarted

  @modules %{
    "workbench.wait_started" => WorkbenchWaitStarted,
    "workbench.placed" => WorkbenchPlaced,
    "session.opened" => SessionOpened,
    "session.busy" => SessionBusy,
    "session.text_written" => TextWritten,
    "session.idle" => SessionIdle,
    "session.cost_reported" => CostReported,
    "session.closed" => SessionClosed
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  def encode(%module{} = event),
    do: %EventData{event_type: Map.fetch!(@types, module), data: Ecto.embedded_dump(event, :json)}

  def decode(%RecordedEvent{event_type: type, data: data}),
    do: Ecto.embedded_load(Map.fetch!(@modules, type), data, :json)
end
