defmodule MataraWeb.Rest.V1.ItemControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  setup :register_and_authorize_owner
  setup :create_order

  describe "index" do
    test "lists the Work Items of an order", %{conn: conn, order: order, item: item} do
      conn = get(conn, ~p"/rest/v1/orders/#{order}/items")

      assert [%{"id" => ^item, "run" => nil, "approval_waiting" => false}] =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "list_items")
    end

    test "lists the Run and the waiting Approval Request", %{conn: conn, order: order, item: item} do
      approval_request_fixture(item)

      conn = get(conn, ~p"/rest/v1/orders/#{order}/items")

      assert [%{"id" => ^item, "run" => %{"number" => 1}, "approval_waiting" => true}] =
               json_response(conn, 200)["data"]
    end
  end

  describe "show item" do
    test "renders the Work Item", %{conn: conn, item: item} do
      conn = get(conn, ~p"/rest/v1/items/#{item}")

      assert %{"id" => ^item, "run" => nil, "approval_waiting" => false} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "get_item")
    end

    test "renders the Run and the waiting Approval Request", %{conn: conn, item: item} do
      approval_request_fixture(item)

      conn = get(conn, ~p"/rest/v1/items/#{item}")

      assert %{"run" => %{"number" => 1}, "approval_waiting" => true} =
               json_response(conn, 200)["data"]
    end
  end

  describe "children" do
    test "lists all children of a Work Item", %{conn: conn, item: item} do
      conn = get(conn, ~p"/rest/v1/items/#{item}/children")
      assert json_response(conn, 200)["data"] == []
      assert_operation_response(conn, "list_children")
    end
  end

  defp create_order(%{scope: scope}) do
    order = work_order_fixture(scope)
    %{order: order.id, item: order.root_item_id}
  end
end
