defmodule Matara.Execution.WorkOrderTest do
  use Matara.DataCase, async: false

  import Matara.ExecutionFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Work
  alias Matara.WorkFixtures
  alias Matara.WorkSubscribers

  setup do
    setup_execution()
  end

  test "a Work Order is carried from created to its finished Work Item through an agent", ctx do
    id = work_item(ctx.provider)

    {_agent, provider} =
      start_agent(ctx,
        tool_calls: [
          {"commit_work_item", %{"understanding" => "Deliver it."}},
          {"return_result", %{"result" => "Delivered."}}
        ],
        between: fn -> WorkSubscribers.run(WorkSubscribers.all(ctx.options)) end
      )

    WorkSubscribers.run(WorkSubscribers.all(ctx.options))

    wb = make_ready(ctx, provider)

    assert_receive {:tool_result, %{"result" => %{"content" => [_]} = committed}}, 3_000
    refute committed["isError"]
    assert_receive {:tool_result, %{"result" => %{"content" => [_]} = returned}}, 3_000
    refute returned["isError"]

    WorkSubscribers.run(WorkSubscribers.all(ctx.options))
    {:ok, item} = Work.fetch_work_item(id)
    assert item.state == "in_review"

    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    WorkFixtures.accept_work_item(member, id, %{})
    WorkSubscribers.run(WorkSubscribers.all(ctx.options))

    assert_receive {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}, 3_000
    assert [] = blockers(ctx, id)
    {:ok, item} = Work.fetch_work_item(id)
    assert item.state == "accepted"
  end
end
