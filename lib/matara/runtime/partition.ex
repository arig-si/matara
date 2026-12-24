defmodule Matara.Runtime.Partition do
  @moduledoc false

  alias Matara.EventStore

  @partition "runtime"

  def child_spec(_opts), do: %{id: __MODULE__, start: {__MODULE__, :create, []}}

  def create do
    :ok = EventStore.create_partition(@partition)
    :ignore
  end

  def name, do: @partition
end
