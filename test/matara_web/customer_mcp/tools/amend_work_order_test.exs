defmodule MataraWeb.CustomerMcp.Tools.AmendWorkOrderTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias Matara.Work
  alias MataraWeb.CustomerMcp.Tools.AmendWorkOrder

  test "replies to a push-back on the root Work Item" do
    customer = user(:member)
    %{id: id, root_item_id: root_item_id} = work_order_fixture(customer)

    assert {:ok, _work_item} =
             Work.act(worker_scope(root_item_id), root_item_id, "push_back", %{
               "reasons" => "Clarify the request."
             })

    args = %{"work_order_id" => id, "reply" => "Here is the scope.", "title" => "Deliveries"}

    assert {:ok, %{"id" => ^id, "root_work_item" => root_work_item}} =
             call_tool(AmendWorkOrder, customer, args)

    assert %{"id" => ^root_item_id, "state" => "in_handoff", "title" => "Deliveries"} =
             root_work_item
  end

  test "refuses a blank reply" do
    customer = user(:member)
    %{id: id} = work_order_fixture(customer)

    assert {:error, %{"code" => "invalid_input", "fields" => %{"reply" => [_]}}} =
             call_tool(AmendWorkOrder, customer, %{"work_order_id" => id, "reply" => " "})
  end
end
