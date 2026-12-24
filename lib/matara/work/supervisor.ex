defmodule Matara.Work.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.Environment
  alias Matara.EventStore
  alias Matara.Work.Projections

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [Matara.Work.Partition] ++ projections()
    Supervisor.init(children, strategy: :one_for_one)
  end

  defp projections do
    if Environment.sandbox?() or Environment.iex?() do
      []
    else
      [
        EventStore.subscriber_spec(Projections.Asks.projection()),
        EventStore.subscriber_spec(Projections.Attachments.projection()),
        EventStore.subscriber_spec(Projections.Blockers.projection()),
        EventStore.subscriber_spec(Projections.Inbox.projection()),
        EventStore.subscriber_spec(Projections.History.projection()),
        EventStore.subscriber_spec(Projections.WorkItems.projection()),
        EventStore.subscriber_spec(Projections.WorkOrders.projection()),
        EventStore.subscriber_spec(Projections.WorkParts.projection())
      ]
    end
  end
end
