defmodule EventStoreCase do
  @moduledoc false
  use ExUnit.CaseTemplate

  using do
    quote do
      import Ecto.Query
      import EventStoreCase

      alias Matara.EventStore
      alias Matara.Repo
    end
  end

  setup tags do
    Matara.DataCase.setup_sandbox(tags)
    id = System.unique_integer([:positive, :monotonic])
    %{stream: "#{inspect(tags.module)}.#{tags.test}##{id}"}
  end

  def create_partition(partition) do
    {:ok, partition_id} = Matara.EventStore.create_partition(partition)
    :ok = EventSourcing.Sandbox.create_partitions(Matara.Repo, [partition])
    {:ok, partition_id}
  end
end
