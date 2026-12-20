defmodule MataraWeb.Rest.V1.ItemControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Access.Scope
  alias Matara.Runtime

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
      raise_approval_request(item)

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
      raise_approval_request(item)

      conn = get(conn, ~p"/rest/v1/items/#{item}")

      assert %{"run" => %{"number" => 1}, "approval_waiting" => true} =
               json_response(conn, 200)["data"]
    end
  end

  defp create_order(%{scope: scope}) do
    order = work_order_fixture(scope)
    %{order: order.id, item: order.root_item_id}
  end

  defp raise_approval_request(item) do
    {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})

    {:ok, :created, _request} =
      Runtime.raise_approval_request(Scope.system(), item, %{
        "run" => 1,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })
  end
end
