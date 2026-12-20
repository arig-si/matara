defmodule MataraWeb.Rest.V1.RunControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Access.Scope
  alias Matara.Runtime

  setup :register_and_authorize_owner

  setup %{scope: scope} do
    order = work_order_fixture(scope)
    %{order: order.id, item: order.root_item_id}
  end

  describe "index" do
    test "lists the current Run of each Work Item of a Work Order", ctx do
      report_running(ctx.item)

      conn = get(ctx.conn, ~p"/rest/v1/orders/#{ctx.order}/runs")

      assert [%{"work_item_id" => item, "number" => 1, "state" => %{"value" => "running"}}] =
               json_response(conn, 200)["data"]

      assert item == ctx.item
      assert_operation_response(conn, "list_runs")
    end

    test "lists nothing before a Work Item runs", ctx do
      conn = get(ctx.conn, ~p"/rest/v1/orders/#{ctx.order}/runs")
      assert json_response(conn, 200)["data"] == []
    end
  end

  describe "show" do
    test "renders the current Run of a Work Item", ctx do
      report_running(ctx.item)

      conn = get(ctx.conn, ~p"/rest/v1/items/#{ctx.item}/run")

      assert %{"work_item_id" => item, "number" => 1, "setup_output" => nil} =
               json_response(conn, 200)["data"]

      assert item == ctx.item
      assert_operation_response(conn, "get_run")
    end

    test "renders not found before the Work Item runs", ctx do
      assert_error_sent 404, fn -> get(ctx.conn, ~p"/rest/v1/items/#{ctx.item}/run") end
    end
  end

  defp report_running(item),
    do: {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})
end
