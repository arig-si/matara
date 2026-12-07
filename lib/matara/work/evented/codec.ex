defmodule Matara.Work.Evented.Codec do
  @moduledoc false

  alias Matara.EventStore.{EventData, RecordedEvent}

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    AskClosed,
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned,
    WorkOrderCreated,
    WorkOrderSubmitted
  }

  @modules %{
    "work_order.created" => WorkOrderCreated,
    "work_order.submitted" => WorkOrderSubmitted,
    "work_item.created" => WorkItemCreated,
    "work_item.committed" => WorkItemCommitted,
    "work_item.pushed_back" => WorkItemPushedBack,
    "work_item.amended" => WorkItemAmended,
    "work_item.returned" => WorkItemReturned,
    "work_item.accepted" => WorkItemAccepted,
    "work_item.rejected" => WorkItemRejected,
    "work_item.cancelled" => WorkItemCancelled,
    "ask.asked" => AskAsked,
    "ask.answered" => AskAnswered,
    "ask.closed" => AskClosed
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  def encode(%module{} = event),
    do: %EventData{event_type: Map.fetch!(@types, module), data: Ecto.embedded_dump(event, :json)}

  def decode(%RecordedEvent{event_type: type, data: data}),
    do: Ecto.embedded_load(Map.fetch!(@modules, type), data, :json)
end
