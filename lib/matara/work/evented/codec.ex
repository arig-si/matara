defmodule Matara.Work.Evented.Codec do
  @moduledoc false

  alias Matara.EventStore.{EventData, RecordedEvent}

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    AskClosed,
    RunnerCrashesCounted,
    RunnerHeld,
    RunnerNotResponding,
    RunnerRetried,
    RunnerRunDecided,
    RunnerSilencesForgotten,
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPaused,
    WorkItemProfileChanged,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned,
    WorkItemSpendReported,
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
    "work_item.spend_reported" => WorkItemSpendReported,
    "work_item.budget_changed" => WorkItemBudgetChanged,
    "work_item.paused" => WorkItemPaused,
    "work_item.resumed" => WorkItemResumed,
    "work_item.profile_changed" => WorkItemProfileChanged,
    "ask.asked" => AskAsked,
    "ask.answered" => AskAnswered,
    "ask.closed" => AskClosed,
    "runner.held" => RunnerHeld,
    "runner.retried" => RunnerRetried,
    "runner.crashes_counted" => RunnerCrashesCounted,
    "runner.not_responding" => RunnerNotResponding,
    "runner.silences_forgotten" => RunnerSilencesForgotten,
    "runner.run_decided" => RunnerRunDecided
  }
  @types Map.new(@modules, fn {type, module} -> {module, type} end)

  def encode(%module{} = event),
    do: %EventData{event_type: Map.fetch!(@types, module), data: Ecto.embedded_dump(event, :json)}

  def decode(%RecordedEvent{event_type: type, data: data}),
    do: Ecto.embedded_load(Map.fetch!(@modules, type), data, :json)
end
