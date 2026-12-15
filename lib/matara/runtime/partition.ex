defmodule Matara.Runtime.Partition do
  @moduledoc false
  use Agent

  @partition "runtime"

  def start_link(_opts) do
    Agent.start_link(
      fn ->
        {:ok, id} = EventSourcing.create_partition(@partition)
        id
      end,
      name: __MODULE__
    )
  end

  def id, do: Agent.get(__MODULE__, & &1)

  def name, do: @partition
end
