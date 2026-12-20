defmodule MataraWeb.Rest.V1.ItemControllerTest do
  use MataraWeb.ConnCase, async: false

  import OpenApiSpex.TestAssertions

  alias Matara.Access.Scope
  alias Matara.EventStore
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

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

  describe "amend item" do
    setup :push_back

    test "renders the Work Item when data is valid", %{conn: conn, item: item} do
      conn =
        post(conn, ~p"/rest/v1/items/#{item}/amend", %{"reply" => "Clarified.", "title" => "New"})

      assert %{"id" => ^item, "state" => "in_handoff", "title" => "New"} =
               json_response(conn, 200)["data"]

      assert_operation_response(conn, "amend_item")
    end

    test "renders errors when data is invalid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/amend", %{"reply" => ""})
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "accept item" do
    setup :return_for_review

    test "renders the accepted Work Item", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/accept", %{})
      assert %{"id" => ^item, "state" => "accepted"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "accept_item")
    end
  end

  describe "accept item outside review" do
    test "renders a conflict when the Work Item is not in review", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/accept", %{})
      assert json_response(conn, 409)["errors"] != %{}
    end
  end

  describe "reject item" do
    setup :return_for_review

    test "renders the rejected Work Item", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/reject", %{"reason" => "Not enough."})
      assert %{"id" => ^item, "state" => "in_work"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "reject_item")
    end

    test "renders errors when data is invalid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/reject", %{"reason" => ""})
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "cancel item" do
    test "renders the cancelled Work Item", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/cancel", %{"reason" => "No longer needed."})
      assert %{"id" => ^item, "state" => "cancelled"} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "cancel_item")
    end

    test "renders errors when data is invalid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/cancel", %{"reason" => 1})
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "change item budget" do
    test "renders the Work Item when data is valid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/change-budget", %{"delta_nano" => 10})
      assert %{"id" => ^item} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "change_item_budget")
    end

    test "renders errors when data is invalid", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/change-budget", %{"delta_nano" => nil})
      assert json_response(conn, 422)["errors"] != %{}
    end
  end

  describe "retry item" do
    test "renders the Work Item without its Blocker", %{conn: conn, item: item} do
      subscribers = WorkSubscribers.start()

      start_supervised!(
        EventStore.subscriber_spec(Projections.Blockers.projection(),
          callers: [self()],
          listen: false,
          poll_interval: :infinity
        )
      )

      report = %{"value" => "image_incompatible", "run" => 1, "reason" => "no arm64"}
      {:ok, _} = Runtime.report_state(Scope.system(), item, report)
      WorkSubscribers.settle(subscribers)

      conn = post(conn, ~p"/rest/v1/items/#{item}/retry", %{"reason" => "Rebuilt the image."})
      assert %{"id" => ^item, "blockers" => []} = json_response(conn, 200)["data"]
      assert_operation_response(conn, "retry_item")
    end

    test "renders a conflict when the Runtime raised no Blocker", %{conn: conn, item: item} do
      conn = post(conn, ~p"/rest/v1/items/#{item}/retry", %{})
      assert json_response(conn, 409)["errors"] != %{}
    end
  end

  defp push_back(%{item: item}) do
    {:ok, _, _} = Work.push_back_work_item(worker_scope(item), item, %{"reasons" => "Clarify."})
    :ok
  end

  defp return_for_review(%{item: item}) do
    {:ok, _, _} = Work.commit_work_item(worker_scope(item), item, %{"understanding" => "Ready"})
    {:ok, _, _} = Work.return_work_item(worker_scope(item), item, %{"result" => "Done."})
    :ok
  end

  defp create_order(%{scope: scope}) do
    order = work_order_fixture(scope)
    %{order: order.id, item: order.root_item_id}
  end
end
