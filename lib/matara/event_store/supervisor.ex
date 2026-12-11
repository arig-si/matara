defmodule Matara.EventStore.Supervisor do
  @moduledoc false
  use Supervisor

  alias Matara.EventStore.Subscriber

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    children = [
      {Registry, keys: :unique, name: Subscriber.registry()},
      {Postgrex.Notifications,
       Keyword.merge(Matara.Repo.config(),
         name: Matara.EventStore.Notifications,
         auto_reconnect: true
       )}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
