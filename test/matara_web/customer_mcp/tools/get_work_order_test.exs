defmodule MataraWeb.CustomerMcp.Tools.GetWorkOrderTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.GetWorkOrder

  test "returns the Work Order with what needs the User" do
    submitter = user(:member)
    %{id: id} = work_order = work_order_fixture(submitter)
    ask_id = ask_fixture(work_order)

    assert {:ok,
            %{
              "work_order_id" => ^id,
              "state" => "in_handoff",
              "needs_you" => %{"asks" => %{"data" => [%{"ask_id" => ^ask_id}]}}
            }} = call_tool(GetWorkOrder, submitter, %{"work_order_id" => id})
  end

  test "continues each page from its own cursor" do
    submitter = user(:member)
    work_order = work_order_fixture(submitter)
    [first, last] = Enum.sort([ask_fixture(work_order), ask_fixture(work_order)])

    assert {:ok, %{"needs_you" => %{"asks" => %{"data" => [%{"ask_id" => ^last}]}}}} =
             call_tool(GetWorkOrder, submitter, %{
               "work_order_id" => work_order.id,
               "asks_after" => first,
               "approvals_after" => Ecto.UUID.generate(),
               "trouble_after" => work_order.root_item_id
             })
  end

  test "does not find an unknown Work Order" do
    assert {:error, %{"code" => "not_found"}} =
             call_tool(GetWorkOrder, user(:viewer), %{"work_order_id" => missing_work_order_id()})
  end
end
