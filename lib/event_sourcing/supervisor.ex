defmodule EventSourcing.Supervisor do
  @moduledoc false
  use Supervisor

  def start_link(store), do: Supervisor.start_link(__MODULE__, store, name: store)

  @impl true
  def init(store) do
    children = [
      {EventSourcing.SubscriberSupervisor, store},
      {EventSourcing.AggregateSupervisor, store}
    ]

    Supervisor.init(children, strategy: :one_for_one)
  end
end
