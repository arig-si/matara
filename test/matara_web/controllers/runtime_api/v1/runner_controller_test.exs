defmodule MataraWeb.RuntimeApi.V1.RunnerControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  setup [:register_and_authorize_runtime, :authorize_runner]

  describe "reads" do
    test "render the Runner's Work Item, Station, Revision and Floor", %{conn: conn, item: item} do
      for {path, operation} <- [
            {"/work-item", "runner_work_item"},
            {"/station", "runner_station"},
            {"/stations", "list_runner_handoff_destinations"},
            {"/revision", "runner_revision"},
            {"/floor", "runner_floor"}
          ] do
        conn = get(conn, "/runtime/v1/runner" <> path)
        assert json_response(conn, 200)["data"]
        assert_operation_response(conn, operation)
      end

      assert %{"id" => ^item} =
               conn
               |> get(~p"/runtime/v1/runner/work-item")
               |> json_response(200)
               |> Map.fetch!("data")
    end
  end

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
