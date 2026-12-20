defmodule Matara.CrossContext.WorkItemStatusTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.CrossContext
  alias Matara.CrossContext.WorkItemStatus
  alias Matara.Runtime

  setup do
    user = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    %{user: user, order: work_order_fixture(user)}
  end

  test "has no Run and no waiting Approval Request for a fresh Work Item", ctx do
    assert %WorkItemStatus{run: nil, approval_waiting: false} =
             status = CrossContext.get_work_item_status!(ctx.user, ctx.order.root_item_id)

    assert to_string(status.item.id) == ctx.order.root_item_id
  end

  test "carries the current Run and whether an Approval Request is waiting", ctx do
    item_id = ctx.order.root_item_id
    worker_scope(item_id)
    record_run(item_id)

    {:ok, :created, request} =
      Runtime.raise_approval_request(Scope.system(), item_id, %{
        "run" => 1,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })

    assert %WorkItemStatus{run: %{run: 1}, approval_waiting: true} =
             CrossContext.get_work_item_status!(ctx.user, item_id)

    {:ok, _} = Runtime.answer_approval_request(ctx.user, request.id, %{"action" => "reject"})

    assert %WorkItemStatus{approval_waiting: false} =
             CrossContext.get_work_item_status!(ctx.user, item_id)
  end

  test "lists the Work Items of a Work Order, each with its own status", ctx do
    assert {:ok, %{data: [%WorkItemStatus{run: nil, approval_waiting: false} = status]}} =
             CrossContext.list_work_item_statuses(ctx.user, ctx.order.id, %{})

    assert to_string(status.item.id) == ctx.order.root_item_id
  end

  test "raises for a Work Item the user cannot read", ctx do
    assert_raise Ecto.NoResultsError, fn ->
      CrossContext.get_work_item_status!(ctx.user, Matara.Ids.new_work_item_id())
    end
  end
end
