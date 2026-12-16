defmodule EventSourcing.Supervisor do
  @moduledoc false
  use Supervisor

  def registry(store), do: Module.concat(store, Registry)
  def notifications(store), do: Module.concat(store, Notifications)

  def start_link(store), do: Supervisor.start_link(__MODULE__, store, name: store)

  @impl true
  def init(store) do
    children = [
      {Registry, keys: :unique, name: registry(store)},
      {Postgrex.Notifications,
       Keyword.merge(store.repo().config(),
         name: notifications(store),
         auto_reconnect: true
       )}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
