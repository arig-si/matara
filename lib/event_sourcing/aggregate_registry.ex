defmodule EventSourcing.AggregateRegistry do
  @moduledoc false

  @callback child_specs(store :: module()) :: [Supervisor.child_spec() | {module(), term()}]
  @callback name(store :: module(), stream_name :: String.t()) :: GenServer.name()
end
