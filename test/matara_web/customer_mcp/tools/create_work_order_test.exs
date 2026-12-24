defmodule MataraWeb.CustomerMcp.Tools.CreateWorkOrderTest do
  use MataraWeb.CustomerMcpCase, async: true

  alias MataraWeb.CustomerMcp.Tools.CreateWorkOrder

  setup do
    floor = floor_fixture()

    %{
      floor: floor,
      args: %{
        "floor_id" => to_string(floor.id),
        "title" => "Delivery",
        "request" => "Prepare the delivery.",
        "budget_nano" => 100
      }
    }
  end

  test "submits a Work Order and returns it", %{floor: floor, args: args} do
    submitter = user(:member)
    customer = user(:viewer)

    args =
      Map.merge(args, %{
        "customer_id" => customer.subject_id,
        "due_on" => "2027-01-02",
        "acceptance" => nil,
        "attachments" => [%{"label" => "Scope", "url" => "https://example.com/scope"}]
      })

    assert {:ok, work_order} = call_tool(CreateWorkOrder, submitter, args)

    assert %{
             "id" => "wo_" <> _,
             "floor_id" => floor_id,
             "revision_id" => revision_id,
             "customer_id" => customer_id,
             "due_on" => "2027-01-02",
             "root_work_item_id" => root_work_item_id,
             "root_work_item" => %{
               "id" => root_work_item_id,
               "title" => "Delivery",
               "state" => "in_handoff",
               "budget_nano" => 100,
               "attachments" => [%{"label" => "Scope", "url" => "https://example.com/scope"}]
             }
           } = work_order

    assert floor_id == to_string(floor.id)
    assert revision_id == to_string(floor.default_revision_id)
    assert customer_id == customer.subject_id
  end

  test "names the fields the Work Order refuses", %{args: args} do
    member = user(:member)

    assert {:error, %{"code" => "invalid_input", "fields" => %{"title" => [_]}}} =
             call_tool(CreateWorkOrder, member, %{args | "title" => ""})

    attachments = [%{"label" => "Scope", "url" => "file:///tmp/scope"}]

    assert {:error, %{"code" => "invalid_input", "fields" => %{"attachments[0].url" => [_]}}} =
             call_tool(CreateWorkOrder, member, Map.put(args, "attachments", attachments))
  end

  test "refuses a Viewer", %{args: args} do
    assert {:error, %{"code" => "forbidden"}} = call_tool(CreateWorkOrder, user(:viewer), args)
  end

  test "its schema refuses a budget that is not a positive integer", %{args: args} do
    for budget <- [0, "100", 10.5] do
      assert {:error, [_ | _]} = CreateWorkOrder.mcp_schema(%{args | "budget_nano" => budget})
    end
  end
end
