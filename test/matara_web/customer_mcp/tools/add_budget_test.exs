defmodule MataraWeb.CustomerMcp.Tools.AddBudgetTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.AddBudget

  test "changes the budget of the root Work Item" do
    customer = user(:member)
    %{id: id} = work_order_fixture(customer)

    assert {:ok, %{"id" => ^id, "root_work_item" => %{"budget_nano" => 110}}} =
             call_tool(AddBudget, customer, %{"work_order_id" => id, "delta_nano" => 10})

    assert {:ok, %{"root_work_item" => %{"budget_nano" => 109}}} =
             call_tool(AddBudget, customer, %{"work_order_id" => id, "delta_nano" => -1})
  end

  test "refuses a change of zero" do
    customer = user(:member)
    %{id: id} = work_order_fixture(customer)

    assert {:error, %{"code" => "invalid_input", "fields" => %{"delta_nano" => [_]}}} =
             call_tool(AddBudget, customer, %{"work_order_id" => id, "delta_nano" => 0})
  end
end
