defmodule Matara.Work.WorkOrderTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder

  setup do
    params = %{
      floor_id: Ecto.UUID.generate(),
      revision_id: Ecto.UUID.generate(),
      station_id: Ecto.UUID.generate(),
      customer_id: Ecto.UUID.generate(),
      due_on: ~D[2026-12-31],
      title: "Delivery",
      request_text_id: Ecto.UUID.generate(),
      acceptance_text_id: nil,
      profile: "default",
      budget_nano: 100,
      root_work_item_id: Ids.new_work_item_id(),
      submitted_by_user_id: Ecto.UUID.generate()
    }

    %{params: params, new: %WorkOrder{id: Ids.new_work_order_id()}}
  end

  defp rebuild(events), do: Enum.reduce(events, %WorkOrder{}, &WorkOrder.apply_event(&2, &1))

  describe "submit_work_order/2" do
    test "creates and submits the Work Order with its root Work Item", %{params: p, new: new} do
      id = new.id
      root = p.root_work_item_id
      user = p.submitted_by_user_id
      request = p.request_text_id

      assert {:ok,
              [
                %WorkOrderCreated{
                  work_order_id: ^id,
                  floor_id: floor,
                  revision_id: revision,
                  customer_id: customer,
                  due_on: ~D[2026-12-31]
                },
                %WorkOrderSubmitted{
                  work_order_id: ^id,
                  root_work_item_id: ^root,
                  submitted_by_user_id: ^user
                },
                %WorkItemCreated{
                  work_item_id: ^root,
                  work_order_id: ^id,
                  station_id: station,
                  title: "Delivery",
                  request_text_id: ^request,
                  acceptance_text_id: nil,
                  profile: "default",
                  budget_nano: 100
                }
              ]} = WorkOrder.submit_work_order(new, p)

      assert {floor, revision, customer, station} ==
               {p.floor_id, p.revision_id, p.customer_id, p.station_id}
    end

    test "refuses a Work Order that already exists", %{params: params, new: new} do
      {:ok, events} = WorkOrder.submit_work_order(new, params)
      submitted = rebuild(events)
      created = rebuild(Enum.take(events, 1))

      assert {:error, {:conflict, "the Work Order is not new"}} =
               WorkOrder.submit_work_order(submitted, params)

      assert {:error, {:conflict, "the Work Order is not new"}} =
               WorkOrder.submit_work_order(created, params)
    end
  end

  describe "apply_event/2" do
    test "rebuilds the submitted Work Order from its events", %{params: params, new: new} do
      {:ok, events} = WorkOrder.submit_work_order(new, params)
      root = params.root_work_item_id

      assert %WorkOrder{
               status: :submitted,
               root_work_item_id: ^root,
               due_on: ~D[2026-12-31],
               work_items: %{^root => %{id: ^root, title: "Delivery", budget_nano: 100}}
             } = work_order = rebuild(events)

      assert work_order.id == new.id
      assert work_order.floor_id == params.floor_id
      assert work_order.submitted_by_user_id == params.submitted_by_user_id
    end
  end
end
