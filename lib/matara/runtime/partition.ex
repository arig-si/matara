defmodule Matara.Runtime.Partition do
  @moduledoc false
  use Agent

  alias Matara.Environment
  alias Matara.EventStore

  @partition "runtime"

  def start_link(_opts) do
    Agent.start_link(
      fn ->
        {:ok, id} = EventStore.create_partition(@partition)
        id
      end,
      name: __MODULE__
    )
  end

  def id do
    if Environment.sandbox?(),
      do: EventStore.sandbox_partition(@partition).id,
      else: Agent.get(__MODULE__, & &1)
  end

  def name, do: @partition
end
