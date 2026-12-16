defmodule EventSourcing.AggregateRegistry do
  @moduledoc false

  @callback child_specs(store :: module()) :: [Supervisor.child_spec() | Supervisor.module_spec()]
  @callback name(store :: module(), stream_name :: String.t()) :: GenServer.name()
  @callback start_child(store :: module(), stream_name :: String.t(), Supervisor.child_spec()) ::
              DynamicSupervisor.on_start_child()
end
