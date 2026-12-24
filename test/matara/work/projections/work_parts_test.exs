defmodule Matara.Work.Projections.WorkPartsTest do
  use Matara.DataCase, async: true

  alias Matara.EventStore
  alias Matara.Work
  alias Matara.Work.Projections.WorkParts

  setup :assigned_work_order

  test "projecting the events again gives the same Work Parts", ctx do
    for parts <- [
          [%{"key" => "core", "title" => "Core"}, %{"key" => "build", "title" => "Build"}],
          [%{"key" => "core", "title" => "Prove it", "state" => "started"}],
          [%{"key" => "build", "depends_on" => ["core"]}, %{"key" => "core", "state" => "done"}]
        ] do
      {:ok, _, _version} = Work.upsert_work_parts(ctx.supplier, ctx.root, %{"parts" => parts})
    end

    :ok = EventStore.run_in_sandbox(WorkParts.projection())
    {:ok, parts} = Work.list_work_parts(ctx.supplier, ctx.root)

    assert [
             %{key: "core", title: "Prove it", state: "done", depends_on: []},
             %{key: "build", title: "Build", state: "planned", depends_on: ["core"]}
           ] = parts

    :ok = EventStore.run_in_sandbox(%{WorkParts.projection() | name: "work_parts_again"})
    assert {:ok, ^parts} = Work.list_work_parts(ctx.supplier, ctx.root)
  end
end
