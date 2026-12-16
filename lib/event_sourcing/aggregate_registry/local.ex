defmodule EventSourcing.AggregateRegistry.Local do
  @moduledoc false
  @behaviour EventSourcing.AggregateRegistry

  @impl true
  def child_specs(store), do: [{Registry, keys: :unique, name: registry(store)}]

  @impl true
  def name(store, stream_name), do: {:via, Registry, {registry(store), stream_name}}

  defp registry(store), do: Module.concat(store, AggregateRegistry)
end
