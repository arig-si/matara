defmodule MataraWeb.Rest.V1.OrderControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  @create_attrs %{
    "title" => "Delivery",
    "request" => "Prepare the delivery.",
    "budget_nano" => 100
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

      assert %{"id" => ^id, "root_work_item" => %{"title" => "Delivery"}} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "get_order")
    end

    test "answers with the attachments the order was submitted with", %{conn: conn} do
      attachment = %{"label" => "Scope", "url" => "https://example.com/scope"}

      attrs =
        Map.merge(@create_attrs, %{
          "floor_id" => floor_fixture().id,
          "attachments" => [attachment]
        })

      conn = post(conn, ~p"/rest/v1/orders", JSON.encode!(attrs))

      assert %{"root_work_item" => %{"attachments" => [%{"label" => "Scope"}]}} =
               json_response(conn, 201)["data"]
    end

    test "renders errors when data is invalid", %{conn: conn} do
      conn = post(conn, ~p"/rest/v1/orders", JSON.encode!(@invalid_attrs))
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "show order" do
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
