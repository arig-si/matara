defmodule Matara.CrossContext.WorkItemStatusTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.CrossContext.WorkItemStatus
  alias Matara.Ids
  alias Matara.Runtime

  setup do
    scope = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    %{scope: scope, order: work_order_fixture(scope)}
  end

  describe "get_work_item_status!/2" do
    test "has no Run and no waiting Approval Request for a fresh Work Item", ctx do
      assert %WorkItemStatus{run: nil, approval_waiting: false} =
               CrossContext.get_work_item_status!(ctx.scope, ctx.order.root_item_id)
    end

    test "carries the current Run and whether an Approval Request is waiting", ctx do
      item = ctx.order.root_item_id
      request = approval_request_fixture(item)

      assert %WorkItemStatus{run: %{run: 1}, approval_waiting: true} =
               CrossContext.get_work_item_status!(ctx.scope, item)

      {:ok, _} = Runtime.answer_approval_request(ctx.scope, request.id, %{"action" => "reject"})

      assert %WorkItemStatus{approval_waiting: false} =
               CrossContext.get_work_item_status!(ctx.scope, item)
    end

    test "raises for a Work Item that does not exist", ctx do
      assert_raise Ecto.NoResultsError, fn ->
        CrossContext.get_work_item_status!(ctx.scope, Ids.new_work_item_id())
      end
    end
  end

  describe "list_work_item_statuses/3" do
    test "lists each Work Item of a Work Order with its own status", ctx do
      assert {:ok, %{data: [%WorkItemStatus{item: item, run: nil, approval_waiting: false}]}} =
               CrossContext.list_work_item_statuses(ctx.scope, ctx.order.id, %{})

      assert to_string(item.id) == ctx.order.root_item_id
    end
  end
end
