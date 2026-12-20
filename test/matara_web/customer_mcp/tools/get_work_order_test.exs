defmodule MataraWeb.CustomerMcp.Tools.GetWorkOrderTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.GetWorkOrder

  test "returns the Work Order only" do
    submitter = user(:member)
    %{id: id, root_item_id: root_item_id} = work_order = work_order_fixture(submitter)
    ask_fixture(work_order)

    assert {:ok, payload} = call_tool(GetWorkOrder, submitter, %{"work_order_id" => id})

    assert Enum.sort(Map.keys(payload)) ==
             ~w(customer_id due_on floor_id revision_id root_work_item root_work_item_id submitted_by work_order_id)

    assert %{
             "work_order_id" => ^id,
             "root_work_item_id" => ^root_item_id,
             "root_work_item" => %{"id" => ^root_item_id, "state" => "in_handoff"}
           } =
             payload
  end

  test "does not find an unknown Work Order" do
    assert {:error, %{"code" => "not_found"}} =
             call_tool(GetWorkOrder, user(:viewer), %{"work_order_id" => missing_work_order_id()})
  end
end
