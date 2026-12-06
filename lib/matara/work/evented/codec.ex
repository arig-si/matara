defmodule Matara.Work.Evented.Codec do
  @moduledoc false

  alias Matara.EventStore.{EventData, RecordedEvent}
  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}

  @modules %{
    "work_order.created" => WorkOrderCreated,
    "work_order.submitted" => WorkOrderSubmitted,
    "work_item.created" => WorkItemCreated
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  def encode(%module{} = event),
    do: %EventData{event_type: Map.fetch!(@types, module), data: Ecto.embedded_dump(event, :json)}

  def decode(%RecordedEvent{event_type: type, data: data}),
    do: Ecto.embedded_load(Map.fetch!(@modules, type), data, :json)
end
