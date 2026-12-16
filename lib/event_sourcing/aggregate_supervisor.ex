defmodule EventSourcing.AggregateSupervisor do
  @moduledoc false
  use Supervisor

  def start_link(store), do: Supervisor.start_link(__MODULE__, store)

  @impl true
  def init(store) do
    children =
      store.aggregate_registry().child_specs(store) ++
        [{DynamicSupervisor, strategy: :one_for_one, name: supervisor(store)}]

    Supervisor.init(children, strategy: :rest_for_one)
  end

  def lookup_or_start(store, stream_name, child) do
    name = store.aggregate_registry().name(store, stream_name)

    case GenServer.whereis(name) do
      nil -> start_child(store, name, child)
      pid -> {:ok, pid}
    end
  end

  defp start_child(store, name, {module, opts}) do
    spec = Supervisor.child_spec({module, Keyword.put(opts, :name, name)}, restart: :temporary)

    case DynamicSupervisor.start_child(supervisor(store), spec) do
      {:error, {:already_started, pid}} -> {:ok, pid}
      result -> result
    end
  end

  defp supervisor(store), do: Module.concat(store, AggregateSupervisor)
end
