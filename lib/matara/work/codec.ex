defmodule Matara.Work.Codec do
  @moduledoc false

  alias EventSourcing.EventData
  alias EventSourcing.RecordedEvent
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Events.WorkPartCreated
  alias Matara.Work.Events.WorkPartUpdated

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
    "work_item.spend_reported" => WorkItemSpendReported,
    "work_item.budget_changed" => WorkItemBudgetChanged,
    "work_item.paused" => WorkItemPaused,
    "work_item.resumed" => WorkItemResumed,
    "work_item.worker_assigned" => WorkItemWorkerAssigned,
    "ask.asked" => AskAsked,
    "ask.answered" => AskAnswered,
    "ask.closed" => AskClosed,
    "blocker.raised" => BlockerRaised,
    "blocker.cleared" => BlockerCleared,
    "work_part.created" => WorkPartCreated,
    "work_part.updated" => WorkPartUpdated
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  @retired_events [
    "work_item.profile_changed",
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
