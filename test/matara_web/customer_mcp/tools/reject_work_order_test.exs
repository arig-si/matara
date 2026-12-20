defmodule MataraWeb.CustomerMcp.Tools.RejectWorkOrderTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.RejectWorkOrder

  test "rejects the delivery in review" do
    customer = user(:member)
    %{id: id} = work_order = work_order_fixture(customer)
    return_for_review(work_order)

    args = %{"work_order_id" => id, "reason" => "Revise the first section."}

    assert {:ok, %{"id" => ^id, "root_work_item" => %{"state" => "in_work"}}} =
             call_tool(RejectWorkOrder, customer, args)
  end

  test "refuses a blank reason" do
    customer = user(:member)
    %{id: id} = work_order_fixture(customer)

    assert {:error, %{"code" => "invalid_input", "fields" => %{"reason" => [_]}}} =
             call_tool(RejectWorkOrder, customer, %{"work_order_id" => id, "reason" => " "})
  end
end
