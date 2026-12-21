defmodule MataraWeb.CustomerMcp.Tools.CancelWorkOrderTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.CancelWorkOrder

  test "cancels the Work Order" do
    customer = user(:member)
    %{id: id} = work_order_fixture(customer)

    args = %{"work_order_id" => id, "reason" => "Delivery is no longer needed."}

    assert {:ok, %{"id" => ^id, "root_work_item" => %{"state" => "cancelled"}}} =
             call_tool(CancelWorkOrder, customer, args)
  end

  test "refuses a User who is not its customer" do
    %{id: id} = work_order_fixture(user(:member))

    assert {:error, %{"code" => "forbidden"}} =
             call_tool(CancelWorkOrder, user(:viewer), %{"work_order_id" => id})
  end

  test "does not find an unknown Work Order" do
    assert {:error, %{"code" => "not_found"}} =
             call_tool(CancelWorkOrder, user(:member), %{
               "work_order_id" => missing_work_order_id()
             })
  end
end
