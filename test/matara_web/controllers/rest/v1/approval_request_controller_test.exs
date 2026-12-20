defmodule MataraWeb.Rest.V1.ApprovalRequestControllerTest do
  use MataraWeb.ConnCase, async: true

  import OpenApiSpex.TestAssertions

  alias Matara.Access.Scope
  alias Matara.Runtime

  @answer_attrs %{"action" => "reject"}
  @invalid_attrs %{"action" => "allow_for_work_item"}

  setup :register_and_authorize_owner
  setup :create_approval_request

  describe "index" do
    test "lists all approval_requests", %{conn: conn, approval_request: id} do
      conn = get(conn, ~p"/rest/v1/approval-requests")
      assert [%{"id" => ^id, "state" => "waiting"}] = json_response(conn, 200)["data"]
      assert_operation_response(conn, "list_approval_requests")
    end
  end

  describe "show approval_request" do
    test "renders approval_request", %{conn: conn, approval_request: id} do
      conn = get(conn, ~p"/rest/v1/approval-requests/#{id}")
      assert %{"id" => ^id, "station_name" => "lead"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "get_approval_request")
    end
  end

  describe "answer approval_request" do
    test "renders approval_request when data is valid", %{conn: conn, approval_request: id} do
      conn = put(conn, ~p"/rest/v1/approval-requests/#{id}/answer", JSON.encode!(@answer_attrs))

      assert %{"id" => ^id, "state" => "answered", "action" => "reject"} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "answer_approval_request")
    end

    test "renders errors when data is invalid", %{conn: conn, approval_request: id} do
      conn = put(conn, ~p"/rest/v1/approval-requests/#{id}/answer", JSON.encode!(@invalid_attrs))
      assert %{"action" => [_]} = json_response(conn, 422)["errors"]
    end
  end

  defp create_approval_request(%{scope: scope}) do
    %{root_item_id: item} = work_order_fixture(scope)
    {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})

    {:ok, :created, approval_request} =
      Runtime.raise_approval_request(Scope.system(), item, %{
        "run" => 1,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })

    %{approval_request: to_string(approval_request.id)}
  end
end
