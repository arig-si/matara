defmodule Matara.Work.Projections.WorkOrdersTest do
  use ExUnit.Case, async: true

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.History
  alias Matara.Work.Projections
  alias Matara.Work.Views.WorkOrder

  setup do
    %{id: Ids.new_work_order_id(), root_id: Ids.new_work_item_id()}
  end

  test "inserts the Work Order when it is created", %{id: id} do
    floor_id = Ecto.UUID.generate()
    revision_id = Ecto.UUID.generate()
    customer_id = Ecto.UUID.generate()

    event = %WorkOrderCreated{
      work_order_id: id,
      floor_id: floor_id,
      revision_id: revision_id,
      customer_id: customer_id,
      due_on: ~D[2026-12-31]
    }

    assert [work_order: {:insert, changeset, opts}] = project(Multi.new(), event)

    assert %WorkOrder{
             id: ^id,
             floor_id: ^floor_id,
             revision_id: ^revision_id,
             customer_id: ^customer_id,
             due_on: ~D[2026-12-31],
             status: "created",
             submitted_by_user_id: nil,
             root_work_item_id: nil
           } = Ecto.Changeset.apply_changes(changeset)

    assert opts[:on_conflict] == :nothing
  end

  test "marks the Work Order submitted with its root Work Item", %{id: id, root_id: root_id} do
    user_id = Ecto.UUID.generate()

    event = %WorkOrderSubmitted{
      work_order_id: id,
      root_work_item_id: root_id,
      submitted_by_user_id: user_id
    }

    assert [work_order: {:update_all, query, updates, []}, submitted: {:put, ^id}] =
             project(Multi.new(), event)

    assert [%{expr: {:==, [], [_field, {:^, [], [0]}]}, params: [{^id, _type}]}] = query.wheres

    assert updates == [
             set: [status: "submitted", submitted_by_user_id: user_id, root_work_item_id: root_id]
           ]
  end

  test "leaves the Multi unchanged for an event it does not use", %{id: id, root_id: root_id} do
    multi = Multi.put(Multi.new(), :before, 1)

    assert project(multi, %WorkItemCreated{work_item_id: root_id, work_order_id: id}) ==
             Multi.to_list(multi)
  end

  test "tells the Work Order pages after it is submitted", %{id: id} do
    topic = History.topic(to_string(id))
    Phoenix.PubSub.subscribe(Matara.PubSub, topic)

    Projections.WorkOrders.projection().after_commit.(%{submitted: id})

    assert_received {:work_order_history, _id}
  end

  defp project(multi, event),
    do: multi |> Projections.WorkOrders.projection().project.(event) |> Multi.to_list()
end
