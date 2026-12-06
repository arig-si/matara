defmodule Matara.Work.Views.WorkItemTest do
  use ExUnit.Case, async: true

  alias Ecto.Multi
  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}
  alias Matara.Work.Ids
  alias Matara.Work.Views.WorkItem

  setup do
    %{work_order_id: Ids.new_work_order_id(), id: Ids.new_work_item_id()}
  end

  test "inserts the Work Item when it is created", %{work_order_id: work_order_id, id: id} do
    station_id = Ecto.UUID.generate()

    event = %WorkItemCreated{
      work_item_id: id,
      work_order_id: work_order_id,
      station_id: station_id,
      title: "Delivery",
      request: "Prepare the delivery",
      acceptance: "Delivered",
      profile: "default",
      budget_nano: 100
    }

    assert [{{WorkItem, ^id, :created}, {:insert, changeset, opts}}] =
             Multi.new() |> WorkItem.project(event) |> Multi.to_list()

    assert %WorkItem{
             id: ^id,
             work_order_id: ^work_order_id,
             station_id: ^station_id,
             title: "Delivery",
             request: "Prepare the delivery",
             acceptance: "Delivered",
             profile: "default",
             budget_nano: 100
           } = Ecto.Changeset.apply_changes(changeset)

    assert opts[:on_conflict] == :nothing
  end

  test "leaves the Multi unchanged for events it does not use", ctx do
    multi = Multi.put(Multi.new(), :before, 1)

    for event <- [
          %WorkOrderCreated{work_order_id: ctx.work_order_id},
          %WorkOrderSubmitted{work_order_id: ctx.work_order_id, root_work_item_id: ctx.id}
        ] do
      assert WorkItem.project(multi, event) == multi
    end
  end
end
