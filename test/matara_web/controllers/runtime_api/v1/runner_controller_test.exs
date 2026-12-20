defmodule MataraWeb.RuntimeApi.V1.RunnerControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  setup [:register_and_authorize_runtime, :authorize_runner]

  describe "heartbeat" do
    test "renders the Run when data is valid", %{conn: conn, item: item} do
      conn = put(conn, ~p"/runtime/v1/runner/heartbeat", JSON.encode!(%{"run" => 1}))

      assert %{"work_item_id" => ^item, "heard" => %{"run" => 1}} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "runner_heartbeat")
    end

    test "renders conflict for another run", %{conn: conn} do
      conn = put(conn, ~p"/runtime/v1/runner/heartbeat", JSON.encode!(%{"run" => 0}))
      assert json_response(conn, 409)
    end
  end

  describe "park" do
    test "parks the Runner", %{conn: conn} do
      conn = put(conn, ~p"/runtime/v1/runner/parked", "{}")
      assert response(conn, 204)
    end
  end
end
