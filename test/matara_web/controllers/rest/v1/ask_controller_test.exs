defmodule MataraWeb.Rest.V1.AskControllerTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  @answer_attrs %{"answer" => "Use the latest release."}
  @invalid_attrs %{"answer" => nil}

  setup :register_and_authorize_owner
  setup :create_ask

  describe "index" do
    test "lists the Asks of a Work Order", %{conn: conn, order: order, ask: ask} do
      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks")

      assert %{"data" => [%{"id" => ^ask, "state" => "open"}], "next_after" => nil} =
               json_response(conn, 200)

      assert_operation_response(conn, "list_asks")
    end

    test "lists only the Asks addressed to the caller", %{conn: conn, order: order, ask: ask} do
      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks?addressed_to=me")
      assert [%{"id" => ^ask}] = json_response(conn, 200)["data"]

      member = user_token(user(:member)).token

      conn =
        get(authorize(build_conn(), member), ~p"/rest/v1/orders/#{order}/asks?addressed_to=me")

      assert json_response(conn, 200)["data"] == []
    end

    test "renders errors when the filter is invalid", %{conn: conn, order: order} do
      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks?state=nonsense")
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "answer ask" do
    test "renders the Ask when the answer is valid", %{conn: conn, order: order, ask: ask} do
      conn = put(conn, ~p"/rest/v1/asks/#{ask}/answer", JSON.encode!(@answer_attrs))
      assert %{"id" => ^ask, "state" => "answered"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "answer_ask")

      conn = get(conn, ~p"/rest/v1/orders/#{order}/asks?state=answered")
      assert [%{"id" => ^ask}] = json_response(conn, 200)["data"]
    end

    test "renders errors when the answer is invalid", %{conn: conn, ask: ask} do
      conn = put(conn, ~p"/rest/v1/asks/#{ask}/answer", JSON.encode!(@invalid_attrs))
      assert %{"answer" => [_]} = json_response(conn, 422)["errors"]
    end

    test "renders a conflict for a second answer", %{conn: conn, token: token, ask: ask} do
      conn = put(conn, ~p"/rest/v1/asks/#{ask}/answer", JSON.encode!(@answer_attrs))
      assert json_response(conn, 200)

      conn =
        put(
          authorize(build_conn(), token),
          ~p"/rest/v1/asks/#{ask}/answer",
          JSON.encode!(@answer_attrs)
        )

      assert json_response(conn, 409)
    end
  end

  defp create_ask(%{scope: scope}) do
    order = work_order_fixture(scope)
    ask = ask_fixture(order)
    WorkSubscribers.start_named(Projections.Asks.projection())
    %{order: order.id, ask: ask}
  end
end
