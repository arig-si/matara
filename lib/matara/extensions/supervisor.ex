defmodule Matara.Extensions.Supervisor do
  @moduledoc "The connections with the registered Extensions, the ConnectionManager that keeps them matching the registrations, and the table their health is read from."
  use Supervisor

  alias Matara.Extensions.ConnectionManager
  alias Matara.Extensions.Health
  alias Matara.Extensions.Protocol.StorageHandler
  alias Matara.Extensions.Protocol.TimerHandler

  def child_spec(options),
    do: %{
      id: Keyword.get(options, :name, ConnectionManager),
      start: {__MODULE__, :start_link, [options]},
      type: :supervisor
    }

  def start_link(options) do
    handlers = Map.merge(TimerHandler.handlers(), StorageHandler.handlers())

    options =
      options
      |> Keyword.put_new(:name, ConnectionManager)
      |> Keyword.update(:handlers, handlers, &Map.merge(handlers, &1))

    Supervisor.start_link(__MODULE__, options, name: Module.concat(options[:name], Supervisor))
  end

  @impl true
  def init(options) do
    name = options[:name]
    :ets.new(name, [:named_table, :public, :set, read_concurrency: true])

    :ets.insert(name,
      faults: [Health.unread()],
      connected: [],
      healthy_connected: :unhealthy,
      connections: %{},
      statuses: %{}
    )

    parts = [
      registry: Module.concat(name, Registry),
      tasks: Module.concat(name, Tasks),
      connections: Module.concat(name, Connections)
    ]

    children = [
      {Registry, keys: :unique, name: parts[:registry]},
      {Task.Supervisor, name: parts[:tasks]},
      {DynamicSupervisor, name: parts[:connections], strategy: :one_for_one},
      {ConnectionManager, Keyword.merge(options, parts)}
    ]

    Supervisor.init(children, strategy: :rest_for_one)
  end
end
