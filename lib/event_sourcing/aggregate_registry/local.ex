defmodule EventSourcing.AggregateRegistry.Local do
  @moduledoc false
  @behaviour EventSourcing.AggregateRegistry

  @impl true
  def child_specs(store) do
    [
      {Registry, keys: :unique, name: registry(store)},
      {DynamicSupervisor, strategy: :one_for_one, name: supervisor(store)}
    ]
  end

  @impl true
  def name(store, stream_name), do: {:via, Registry, {registry(store), stream_name}}

  @impl true
  def start_child(store, _stream_name, spec),
    do: DynamicSupervisor.start_child(supervisor(store), spec)

  defp registry(store), do: Module.concat(store, AggregateRegistry)
  defp supervisor(store), do: Module.concat(store, AggregateSupervisor)
end
