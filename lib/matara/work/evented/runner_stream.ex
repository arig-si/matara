defmodule Matara.Work.Evented.RunnerStream do
  @moduledoc """
  Runs a command of `Matara.Work.Runner` on the Runner's own stream, named
  after its Work Item, in the `work` partition. The events and the writes of
  `Matara.Work.Views.WorkItemRunner.project/2` commit in one transaction, with
  the projections given before it. When the append conflicts,
  `Matara.EventStore.execute/4` rebuilds the Runner and decides the command
  again, three times in all. No lock is taken.
  """

  alias Matara.EventStore
  alias Matara.EventStore.Aggregate
  alias Matara.Work.Evented.{Codec, Partition}
  alias Matara.Work.Runner
  alias Matara.Work.Views.WorkItemRunner

  def execute(work_item_id, action, projections \\ []) do
    opts = [
      partition_id: Partition.id(),
      stream_type: "runner",
      attempts: 3,
      projections: projections ++ [&WorkItemRunner.project/2]
    ]

    EventStore.execute(to_string(work_item_id), aggregate(work_item_id), action, opts)
  end

  def rebuild(work_item_id) do
    {runner, _version} = EventStore.rebuild(to_string(work_item_id), aggregate(work_item_id))
    runner
  end

  defp aggregate(work_item_id) do
    %Aggregate{
      initial: %Runner{work_item_id: work_item_id},
      apply: &Runner.apply_event/2,
      encode: &Codec.encode/1,
      decode: &Codec.decode/1
    }
  end
end
