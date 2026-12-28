defmodule Matara.Work.UseCases.Subscriptions do
  @moduledoc false

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Work.Projections

  def subscribe_work_item_views,
    do: Phoenix.PubSub.subscribe(Matara.PubSub, Projections.WorkItems.topic())

  def subscribe_work_item_blockers,
    do: Phoenix.PubSub.subscribe(Matara.PubSub, Projections.Blockers.topic())

  def await_asks(work_order_id, version),
    do: await(Projections.Asks.projection(), work_order_id, version)

  def await_attachments(work_order_id, version),
    do: await(Projections.Attachments.projection(), work_order_id, version)

  def await_blockers(work_order_id, version),
    do: await(Projections.Blockers.projection(), work_order_id, version)

  def await_work_items(work_order_id, version),
    do: await(Projections.WorkItems.projection(), work_order_id, version)

  def await_worker_wake(work_order_id, version) do
    with :ok <- await_work_items(work_order_id, version),
         :ok <- await_blockers(work_order_id, version),
         do: await(Projections.Inbox.projection(), work_order_id, version)
  end

  def await_work_orders(work_order_id, version),
    do: await(Projections.WorkOrders.projection(), work_order_id, version)

  defp await(projection, work_order_id, version) do
    cond do
      Environment.sandbox?() -> EventStore.run_in_sandbox(projection)
      Environment.iex?() -> :ok
      true -> EventStore.await_subscriber(projection, to_string(work_order_id), version)
    end
  end
end
