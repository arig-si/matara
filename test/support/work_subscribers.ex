defmodule Matara.WorkSubscribers do
  @moduledoc false

  alias Matara.EventStore
  alias Matara.Work.Projections

  def all do
    [
      Projections.Asks.projection(),
      Projections.Attachments.projection(),
      Projections.Blockers.projection(),
      Projections.Inbox.projection(),
      Projections.History.projection(),
      Projections.WorkItems.projection(),
      Projections.WorkOrders.projection()
    ]
  end

  def run(subscribers) do
    for _round <- 1..2, subscriber <- subscribers, do: :ok = EventStore.run_in_sandbox(subscriber)
    :ok
  end
end
