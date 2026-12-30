defmodule MataraWeb.Rest.V1.OrderControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.WorkSubscribers

  @create_attrs %{
    "title" => "Delivery",
    "request" => "Prepare the delivery.",
    "budget_nano" => 9_007_199_254_740_991
  }
  @invalid_attrs %{"title" => nil}

  setup :register_and_authorize_owner

  describe "index" do
    test "lists all orders", %{conn: conn} do
      conn = get(conn, ~p"/rest/v1/orders")
      assert json_response(conn, 200)["data"] == []
      assert_operation_response(conn, "list_orders")
    end
  end

  describe "create order" do
    test "renders order when data is valid", %{conn: conn, token: token} do
      attrs = Map.put(@create_attrs, "floor_id", floor_fixture().id)
      conn = post(conn, ~p"/rest/v1/orders", JSON.encode!(attrs))
      assert %{"id" => id} = json_response(conn, 201)["data"]
      assert_operation_response(conn, "submit_order")

      conn = get(authorize(build_conn(), token), ~p"/rest/v1/orders/#{id}")

      assert %{
               "id" => ^id,
               "root_work_item" => %{
                 "title" => "Delivery",
                 "budget_nano" => 9_007_199_254_740_991
               }
             } =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "get_order")
    end

    test "rejects distinct nanodollar budgets that JavaScript parses as the same number", %{
      conn: conn
    } do
      attrs = Map.put(@create_attrs, "floor_id", floor_fixture().id)

      for budget <- [9_007_199_254_740_992, 9_007_199_254_740_993] do
        body = JSON.encode!(%{attrs | "budget_nano" => budget})
        response = post(conn, ~p"/rest/v1/orders", body)
        assert %{"budget_nano" => [_]} = json_response(response, 422)["errors"]
      end
    end

    test "renders errors when data is invalid", %{conn: conn} do
      conn = post(conn, ~p"/rest/v1/orders", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "show order" do
    test "renders the open Blockers of the root Work Item", %{conn: conn, scope: scope} do
      subscribers = WorkSubscribers.all()
      order = work_order_fixture(scope)
      blocker_fixture(order.root_item_id)
      WorkSubscribers.run(subscribers)

      conn = get(conn, ~p"/rest/v1/orders/#{order.id}")
      assert %{"root_work_item" => %{"blockers" => [_]}} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "get_order")
    end

    test "renders a bad request for a malformed id", %{conn: conn} do
      assert_error_sent 400, fn -> get(conn, ~p"/rest/v1/orders/nonsense") end
    end
  end

  describe "history" do
    setup [:create_order]

    test "renders the order's history", %{conn: conn, order: order} do
      conn = get(conn, ~p"/rest/v1/orders/#{order.id}/history")
      assert %{"data" => _, "next_after" => _} = json_response(conn, 200)
      assert_operation_response(conn, "list_work_order_history")
    end
  end

  defp create_order(%{scope: scope}), do: %{order: work_order_fixture(scope)}
end
