defmodule Matara.Runtime.EventHandlers.RaisedBlockersTest do
  use Matara.DataCase, async: true

  alias Matara.Access.Scope
  alias Matara.EventStore
  alias Matara.Runtime
  alias Matara.Runtime.EventHandlers.RaisedBlockers
  alias Matara.Runtime.RunStream
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItem
  alias Matara.WorkSubscribers

  setup :assigned_work_order

  defp row(ctx), do: Repo.get(CurrentRun, ctx.root)

  defp stream_version(id) do
    {:ok, recorded} = EventStore.read(to_string(id))
    length(recorded)
  end

  defp report(ctx, attrs), do: Runtime.report_state(Scope.system(), ctx.root, attrs)

  defp settle(ctx), do: WorkSubscribers.run(ctx.subscribers)

  defp open_blockers(ctx), do: Repo.all(Blocker.open(where(Blocker, work_item_id: ^ctx.root)))

  describe "event_handler/0" do
    test "a runner that crashed three times in a row raises a Blocker as its Worker", ctx do
      before = stream_version(ctx.work_order.id)

      for crashes <- 1..3 do
        assert {:ok, _} = report(ctx, %{"value" => "crashed", "crashes" => crashes, "run" => 0})
      end

      assert %CurrentRun{blocker: %{"reason" => "crashes", "id" => blocker_id}} = row(ctx)

      assert %WorkItemRuns{blocker: %{reason: :crashes}} =
               RunStream.rebuild(ctx.work_order.root_work_item_id)

      assert stream_version(ctx.work_order.id) == before
      settle(ctx)

      assert [%Blocker{reason: "crashes", raised_by: raised_by} = blocker] = open_blockers(ctx)
      assert to_string(blocker.id) == blocker_id
      assert raised_by == "runner:#{ctx.root}"
      assert stream_version(ctx.work_order.id) == before + 1
    end

    test "a runner with no Worker assigned raises its Blocker as its Run without assigning one",
         ctx do
      {:ok, work_order, _version} =
        submit_work_order(ctx.member, %{
          "floor_id" => ctx.work_order.floor_id,
          "title" => "Unassigned",
          "request" => "Deliver",
          "budget_nano" => 100
        })

      id = to_string(work_order.root_work_item_id)

      {:ok, _} =
        Runtime.report_state(Scope.system(), id, %{
          "value" => "image_incompatible",
          "run" => 2,
          "reason" => "no arm64"
        })

      before = stream_version(work_order.id)
      settle(ctx)

      assert [%Blocker{raised_by: raised_by}] =
               Repo.all(Blocker.open(where(Blocker, work_item_id: ^id)))

      assert raised_by == "runner:#{id}"
      assert Repo.get!(WorkItem, id).worker == nil
      assert stream_version(work_order.id) == before + 1
    end

    test "a Blocker of a Work Item that ended before it was raised in Work unblocks the runner",
         ctx do
      {:ok, _} =
        report(ctx, %{"value" => "image_incompatible", "run" => 1, "reason" => "no arm64"})

      {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Not needed"})
      settle(ctx)

      assert open_blockers(ctx) == []
      assert %CurrentRun{blocker: nil} = row(ctx)
    end

    test "redelivering a raised Blocker after the Work Item ends does not unblock the Run", ctx do
      {:ok, _} =
        report(ctx, %{"value" => "image_incompatible", "run" => 1, "reason" => "no arm64"})

      settle(ctx)
      assert [%Blocker{}] = open_blockers(ctx)
      {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Not needed"})

      version = stream_version(ctx.root)
      order_version = stream_version(ctx.work_order.id)

      WorkSubscribers.run([RaisedBlockers.event_handler()])
      assert stream_version(ctx.root) == version
      assert stream_version(ctx.work_order.id) == order_version
    end

    test "a session that gave up raises a Blocker", ctx do
      assert {:ok, %CurrentRun{blocker: %{"reason" => "gave_up", "detail" => "stuck"}}} =
               Runtime.report_session(Scope.system(), ctx.root, %{
                 "status" => "gave_up",
                 "reason" => "stuck",
                 "run" => 0
               })

      settle(ctx)
      assert [%Blocker{reason: "gave_up", detail: "stuck"}] = open_blockers(ctx)
    end
  end
end
