defmodule Matara.CrossContext.WorkItemStatusTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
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
      request = raise_approval_request(item)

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

  defp raise_approval_request(item) do
    {:ok, _} = Runtime.report_state(Scope.system(), item, %{"value" => "running", "run" => 1})

    {:ok, :created, request} =
      Runtime.raise_approval_request(Scope.system(), item, %{
        "run" => 1,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })

    request
  end
end
