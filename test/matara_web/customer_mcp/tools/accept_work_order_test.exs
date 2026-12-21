defmodule MataraWeb.CustomerMcp.Tools.AcceptWorkOrderTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.AcceptWorkOrder

  test "accepts the delivery in review" do
    customer = user(:member)
    %{id: id} = work_order = work_order_fixture(customer)
    return_for_review(work_order)

    assert {:ok, %{"id" => ^id, "root_work_item" => %{"state" => "accepted"}}} =
             call_tool(AcceptWorkOrder, customer, %{"work_order_id" => id})
  end

  test "refuses a Work Order that is not in review" do
    customer = user(:member)
    %{id: id} = work_order_fixture(customer)

    assert {:error, %{"code" => "rule", "message" => message}} =
             call_tool(AcceptWorkOrder, customer, %{"work_order_id" => id})

    assert message =~ "in_review"
  end
end
