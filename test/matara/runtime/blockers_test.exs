defmodule Matara.Runtime.BlockersTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.RunStream
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Runtime.Watch
  alias Matara.Runtime.WorkItemRuns
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItem
  alias Matara.WorkSubscribers

  @silence 60_000

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Raised blockers"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order, _version} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(work_order.root_work_item_id)

    %{
      subscribers: WorkSubscribers.start(),
      owner: owner,
      member: member,
      work_order: work_order,
      root: root,
      supplier: worker_scope(root)
    }
  end

  defp row(ctx), do: Repo.get(CurrentRun, ctx.root)

  defp stream_version(id) do
    {:ok, recorded} = EventStore.read(to_string(id))
    length(recorded)
  end

  defp report(ctx, attrs), do: Runtime.report_state(Scope.system(), ctx.root, attrs)

  defp running(ctx, run), do: report(ctx, %{"value" => "running", "run" => run})

  defp since(ctx, seconds) do
    {:ok, at, 0} = DateTime.from_iso8601(row(ctx).state["since"])
    DateTime.shift(at, second: seconds)
  end

  defp settle(ctx), do: WorkSubscribers.settle(ctx.subscribers)

  defp open_blockers(ctx), do: Repo.all(Blocker.open(where(Blocker, work_item_id: ^ctx.root)))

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
      Work.submit_work_order(ctx.member, %{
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

    {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Not needed"})
    settle(ctx)

    assert open_blockers(ctx) == []
    assert %CurrentRun{blocker: nil} = row(ctx)
  end

  test "redelivering a raised Blocker after the Work Item ends does not unblock the Run", ctx do
    {:ok, _} = report(ctx, %{"value" => "image_incompatible", "run" => 1, "reason" => "no arm64"})
    settle(ctx)
    assert [%Blocker{}] = open_blockers(ctx)
    {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Not needed"})

    version = stream_version(ctx.root)
    order_version = stream_version(ctx.work_order.id)

    [Matara.Runtime.EventHandlers.RaisedBlockers.event_handler()]
    |> WorkSubscribers.start()
    |> WorkSubscribers.settle()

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

  test "a retry after an incompatible image clears the Blocker and starts a new Run", ctx do
    assert {:ok, %CurrentRun{blocker: %{"reason" => "image_incompatible"}}} =
             report(ctx, %{"value" => "image_incompatible", "run" => 1, "reason" => "no arm64"})

    settle(ctx)

    assert {:error, {:forbidden, _}} =
             Runtime.retry_runner(stranger_scope(ctx.root), ctx.root, %{})

    assert {:ok, _, _version} =
             Runtime.retry_runner(ctx.member, ctx.root, %{"reason" => "Rebuilt the image"})

    settle(ctx)

    assert open_blockers(ctx) == []
    assert %CurrentRun{blocker: nil, run: 2} = row(ctx)

    version = stream_version(ctx.root)

    [Matara.Runtime.EventHandlers.ClearedBlockers.event_handler()]
    |> WorkSubscribers.start()
    |> WorkSubscribers.settle()

    assert stream_version(ctx.root) == version

    assert %WorkItemRuns{blocker: nil, run: 2} =
             RunStream.rebuild(ctx.work_order.root_work_item_id)

    assert {:error, :conflict} = Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

    assert {:error, {:rule, "Work Item #{ctx.root} has no Blocker from the Runtime to retry."}} ==
             Runtime.retry_runner(ctx.owner, ctx.root, %{})
  end

  test "a retry after a runner gave up starts a new Run that reports of the old one cannot change",
       ctx do
    report = %{"status" => "gave_up", "reason" => "stuck", "run" => 1}
    assert {:ok, _} = running(ctx, 1)
    assert {:ok, _} = Runtime.report_session(Scope.system(), ctx.root, report)
    settle(ctx)

    assert {:ok, _, _version} = Runtime.retry_runner(ctx.member, ctx.root, %{})
    settle(ctx)

    assert %CurrentRun{blocker: nil, run: 2, state: %{"run" => 1}, session: %{"run" => 1}} =
             retried = row(ctx)

    assert {:error, :conflict} = Runtime.report_session(Scope.system(), ctx.root, report)
    assert {:error, :conflict} = running(ctx, 1)
    assert {:error, :conflict} = Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

    settle(ctx)
    assert row(ctx) == retried
    assert open_blockers(ctx) == []
  end

  test "the Worker clears the Runtime's Blocker through Work, and the Runtime learns of it",
       ctx do
    {:ok, _} =
      Runtime.report_session(Scope.system(), ctx.root, %{
        "status" => "gave_up",
        "reason" => "stuck",
        "run" => 0
      })

    settle(ctx)
    [blocker] = open_blockers(ctx)

    assert {:ok, _, _version} =
             Work.clear_blocker(ctx.supplier, ctx.root, to_string(blocker.id), %{})

    assert {:error, {:rule, message}} =
             Work.clear_blocker(ctx.owner, ctx.root, to_string(blocker.id), %{})

    assert message == "Blocker #{blocker.id} is already cleared."

    settle(ctx)
    assert Repo.reload!(blocker).cleared_by == "runner:#{ctx.root}"
    assert %CurrentRun{blocker: nil, run: 1} = row(ctx)
  end

  test "the Worker raises and clears a Blocker of its own, which the Runtime ignores", ctx do
    attrs = %{"reason" => "needs_access", "detail" => "No key"}
    assert {:ok, _, version} = Work.raise_blocker(ctx.supplier, ctx.root, attrs)
    settle(ctx)
    assert [%Blocker{reason: "needs_access", detail: "No key"} = blocker] = open_blockers(ctx)

    assert {:ok, _, ^version} =
             Work.raise_blocker(
               ctx.supplier,
               ctx.root,
               Map.put(attrs, "id", to_string(blocker.id))
             )

    assert {:error, {:forbidden, message}} =
             Work.raise_blocker(ctx.member, ctx.root, %{"reason" => "needs_access"})

    assert message == "Only the Worker of Work Item #{ctx.root} can raise a Blocker on it."

    assert {:error, {:forbidden, _}} =
             Work.clear_blocker(
               stranger_scope(ctx.root),
               ctx.root,
               to_string(blocker.id),
               %{}
             )

    assert {:ok, _, _version} =
             Work.clear_blocker(ctx.supplier, ctx.root, to_string(blocker.id), %{})

    settle(ctx)
    assert %Blocker{cleared_at: %DateTime{}} = Repo.reload!(blocker)
    assert row(ctx) == nil
  end

  test "replaying the Blockers projection keeps when each was raised and cleared", ctx do
    {:ok, _, _version} =
      Work.raise_blocker(ctx.supplier, ctx.root, %{"reason" => "needs_access"})

    settle(ctx)
    [blocker] = open_blockers(ctx)

    {:ok, _, _version} =
      Work.clear_blocker(ctx.supplier, ctx.root, to_string(blocker.id), %{})

    settle(ctx)
    cleared = Repo.reload!(blocker)

    [Projections.Blockers.projection()] |> WorkSubscribers.start() |> WorkSubscribers.settle()

    assert Repo.reload!(blocker) == cleared
  end

  test "its customer and Worker read a Blocker and others do not", ctx do
    {:ok, _, _version} =
      Work.raise_blocker(ctx.supplier, ctx.root, %{"reason" => "needs_access"})

    settle(ctx)
    [%{id: id} = blocker] = open_blockers(ctx)

    for scope <- [ctx.member, ctx.supplier],
        do: assert({:ok, ^blocker} = Work.fetch_blocker(scope, ctx.root, to_string(id)))

    assert {:error, :not_found} =
             Work.fetch_blocker(stranger_scope(ctx.root), ctx.root, to_string(id))

    assert {:error, :not_found} =
             Work.fetch_blocker(ctx.member, ctx.root, to_string(Work.new_blocker_id()))
  end

  test "a Runner not responding is found, its Run replaced, and blocked after three findings",
       ctx do
    assert {:ok, _} = running(ctx, 1)
    settle(ctx)
    assert :ok = Watch.sweep(since(ctx, 30), @silence)
    assert %CurrentRun{not_responding_count: 0, run: 1} = row(ctx)

    assert :ok = Watch.sweep(since(ctx, 61), @silence)
    assert %CurrentRun{not_responding_count: 1, run: 2, blocker: nil} = row(ctx)
    assert {:error, :conflict} = Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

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
             Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})

    assert {:ok, _, _version} = Work.report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 100})

    settle(ctx)
    assert :ok = Watch.sweep(since(ctx, 3_600), @silence)
    assert %CurrentRun{not_responding_count: 0, run: 0} = row(ctx)
  end
end
