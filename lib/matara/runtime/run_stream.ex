defmodule Matara.Runtime.RunStream do
  @moduledoc false

  alias EventSourcing.Aggregate
  alias Matara.EventStore
  alias Matara.Runtime.Codec
  alias Matara.Runtime.Partition
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Runtime.WorkItemRuns

  def execute(work_item_id, action, projections \\ []) do
    opts = [
      partition_id: Partition.id(),
      stream_type: "work_item_runs",
      attempts: 3,
      projections: projections ++ [&CurrentRun.project/2]
    ]

    with {:ok, runs, _version} <-
           EventStore.execute(to_string(work_item_id), aggregate(work_item_id), action, opts) do
      {:ok, runs}
    end
  end

  def rebuild(work_item_id) do
    {runs, _version} = EventStore.rebuild(to_string(work_item_id), aggregate(work_item_id))
    runs
  end

  defp aggregate(work_item_id) do
    %Aggregate{
      initial: %WorkItemRuns{work_item_id: work_item_id},
      apply: &WorkItemRuns.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }
  end
end
