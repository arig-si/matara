defmodule MataraWeb.Rest.V1.ApprovalHistoryControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Ids
  alias Matara.Runtime.ApprovalHistory

  setup :register_and_authorize_owner

  test "lists a Work Order's approval history, oldest first", %{conn: conn, scope: scope} do
    order = work_order_fixture(scope)
    {:ok, work_order_id} = Ids.parse_work_order_id(order.id)
    {:ok, work_item_id} = Ids.parse_work_item_id(order.root_item_id)

    for kind <- ~w(approval_request_raised approval_request_answered) do
      ApprovalHistory.write(%{
        work_order_id: work_order_id,
        work_item_id: work_item_id,
        kind: kind,
        actor: :system
      })
    end

    conn = get(conn, ~p"/rest/v1/orders/#{order.id}/approval-history")

    assert %{"data" => [raised, answered], "next_after" => nil} = json_response(conn, 200)
    assert %{"kind" => "approval_request_raised", "actor" => %{"kind" => "system"}} = raised
    assert %{"kind" => "approval_request_answered", "work_item_id" => item_id} = answered
    assert item_id == order.root_item_id
    assert_operation_response(conn, "list_approval_history")
  end
end
