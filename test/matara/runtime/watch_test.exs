defmodule Matara.Runtime.WatchTest do
  use Matara.DataCase, async: true

  alias Matara.Access.Scope
  alias Matara.Runtime
  alias Matara.Runtime.RunStream
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Runtime.Watch
  alias Matara.Runtime.WorkItemRuns
  alias Matara.WorkSubscribers

  @silence 60_000

  setup :assigned_work_order

  defp row(ctx), do: Repo.get(CurrentRun, ctx.root)

  defp report(ctx, attrs), do: Runtime.report_state(Scope.system(), ctx.root, attrs)

  defp running(ctx, run), do: report(ctx, %{"value" => "running", "run" => run})

  defp since(ctx, seconds) do
    {:ok, at, 0} = DateTime.from_iso8601(row(ctx).state["since"])
    DateTime.shift(at, second: seconds)
  end

  defp settle(ctx), do: WorkSubscribers.run(ctx.subscribers)

  describe "sweep/2" do
    test "a Runner not responding is found, its Run replaced, and blocked after three findings",
         ctx do
      assert {:ok, _} = running(ctx, 1)
      settle(ctx)
      assert :ok = Watch.sweep(since(ctx, 30), @silence)
      assert %CurrentRun{not_responding_count: 0, run: 1} = row(ctx)

      assert :ok = Watch.sweep(since(ctx, 61), @silence)
      assert %CurrentRun{not_responding_count: 1, run: 2, blocker: nil} = row(ctx)

      assert {:error, :conflict} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

      for run <- 2..3 do
        assert {:ok, _} = running(ctx, run)
        assert :ok = Watch.sweep(since(ctx, 61), @silence)
      end

      assert %CurrentRun{
               not_responding_count: 3,
               run: 4,
               blocker: %{"reason" => "not_responding", "run" => 3}
             } = row(ctx)

      settle(ctx)
      assert {:ok, _, _version} = Runtime.retry_runner(ctx.member, ctx.root, %{})
      settle(ctx)
      assert %CurrentRun{not_responding_count: 0, run: 4, blocker: nil} = row(ctx)
      assert %WorkItemRuns{run: 4} = RunStream.rebuild(ctx.work_order.root_work_item_id)
    end

    test "a runner whose Work Item is paused is not found", ctx do
      assert {:ok, _} = running(ctx, 0)

      assert {:ok, _, _version} =
               commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})

      assert {:ok, _, _version} = report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 100})

      settle(ctx)
      assert :ok = Watch.sweep(since(ctx, 3_600), @silence)
      assert %CurrentRun{not_responding_count: 0, run: 0} = row(ctx)
    end
  end
end
