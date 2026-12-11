defmodule Matara.Runtime.RunStream do
  @moduledoc false

  alias Matara.EventStore
  alias Matara.EventStore.Aggregate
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

    EventStore.execute(to_string(work_item_id), aggregate(work_item_id), action, opts)
  end

  def rebuild(work_item_id) do
    {runner, _version} = EventStore.rebuild(to_string(work_item_id), aggregate(work_item_id))
    runner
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
