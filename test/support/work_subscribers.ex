defmodule Matara.WorkSubscribers do
  @moduledoc false

  alias Matara.EventStore
  alias Matara.Execution.EventHandlers.WorkItemWakeups
  alias Matara.Execution.TreeConfig
  alias Matara.Runtime.EventHandlers
  alias Matara.Work.Projections

  def all(options \\ TreeConfig.default()) do
    [
      Projections.Asks.projection(),
      Projections.Attachments.projection(),
      Projections.Blockers.projection(),
      Projections.Inbox.projection(),
      Projections.History.projection(),
      Projections.WorkItems.projection(),
      Projections.WorkOrders.projection(),
      EventHandlers.ApprovalClosing.event_handler(),
      EventHandlers.RaisedBlockers.event_handler(),
      EventHandlers.ClearedBlockers.event_handler(),
      WorkItemWakeups.event_handler(options)
    ]
  end

  def run(subscribers) do
    for _round <- 1..2, subscriber <- subscribers, do: :ok = EventStore.run_in_sandbox(subscriber)
    :ok
  end
end
