defmodule Matara.LlmWorkers.WalkthroughTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures
  import Matara.LlmWorkersFixtures

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.Work

  setup do
    setup_execution()
  end

  defp submit(ctx) do
    floor = floor_fixture()
    grant(ctx.provider, floor.id)
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))

    {:ok, work_order, _version} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 1_000_000_000_000
      })

    {member, to_string(work_order.root_work_item_id)}
  end

  defp hear_until(check, tries \\ 200) do
    hear_work()
    hear_session()

    cond do
      check.() -> :ok
      tries == 0 -> flunk("it did not happen")
      true -> Process.sleep(10) && hear_until(check, tries - 1)
    end
  end

  test "a Work Item is prepared, worked on, rejected, worked on again and closed", ctx do
    {member, id} = submit(ctx)
    turns = fn -> llm_worker(id).turns end
    stopped? = fn count -> llm_worker(id).state == :stopped and length(turns.()) == count end

    {_agent, provider} =
      start_agent(ctx,
        tool_calls: [{"work_item", %{}}],
        cost: %{"amount" => 0.5, "currency" => "USD"}
      )

    hear_work()
    wb = make_ready(provider)
    hear_until(fn -> stopped?.(1) end)

    assert_received {:prompt, [%{"text" => text}]}
    assert text =~ "You are the Station Worker"
    assert text =~ "Request:\nDeliver"

    assert_received {:tool_result, %{"result" => %{"content" => [%{"text" => view}]}}}
    assert %{"id" => ^id} = JSON.decode!(view)

    worker = worker_scope(id)
    {:ok, _, _} = commit_work_item(worker, id, %{"understanding" => "Do it."})
    {:ok, _, _} = return_work_item(worker, id, %{"result" => "Done."})
    hear_until(fn -> stopped?.(1) end)
    refute_received {:prompt, _}

    {:ok, _, _} = Work.reject_work_item(member, id, %{"reason" => "Not yet."})
    hear_until(fn -> length(turns.()) == 2 end)
    assert_received {:prompt, [%{"text" => text}]}
    assert text =~ "1 pending"

    {:ok, _, _} = cancel_work_item(member, id, %{})
    hear_until(fn -> llm_worker(id).state == :ended end)

    assert_received {:from_matara, "workbench/destroy", %{"workbenchId" => ^wb}}
    assert [] = workbenches()
    assert %{blockers: []} = Work.get_work_item!(member, id)
    assert {:ok, %{own_spend_nano: 500_000_000}} = Work.fetch_work_item(id)
  end
end
