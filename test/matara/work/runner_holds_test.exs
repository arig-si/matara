defmodule Matara.Work.RunnerHoldsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Runner
  alias Matara.Work.RunnerStream
  alias Matara.Work.RunnerWatch
  alias Matara.Work.Views.WorkItemRunner

  @runtime %Scope{kind: :runtime}
  @silence 60_000

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Runners"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, work_order} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(work_order.root_work_item_id)

    %{
      owner: owner,
      member: member,
      work_order: work_order,
      root: root,
      supplier: %Scope{kind: :runner, subject_id: root, station_id: station.id}
    }
  end

  defp row(ctx), do: Repo.get(WorkItemRunner, ctx.root)

  defp stream_version(id) do
    {:ok, recorded} = EventStore.read(to_string(id))
    length(recorded)
  end

  defp actual(ctx, attrs), do: Work.report_actual(@runtime, ctx.root, attrs)

  defp running(ctx, run), do: actual(ctx, %{"value" => "running", "run" => run})

  defp since(ctx, seconds) do
    {:ok, at, 0} = DateTime.from_iso8601(row(ctx).actual["since"])
    DateTime.shift(at, second: seconds)
  end

  test "a runner that crashed three times in a row is held, on its own stream", ctx do
    before = stream_version(ctx.work_order.id)

    for crashes <- 1..3 do
      assert {:ok, _} = actual(ctx, %{"value" => "crashed", "crashes" => crashes, "run" => 0})
    end

    assert %WorkItemRunner{held: :crashes} = row(ctx)

    assert %Runner{hold: %{reason: :crashes}} =
             RunnerStream.rebuild(ctx.work_order.root_work_item_id)

    assert stream_version(ctx.work_order.id) == before
  end

  test "a session that gave up holds the runner", ctx do
    assert {:ok, %WorkItemRunner{held: :gave_up}} =
             Work.report_session(ctx.supplier, ctx.root, %{
               "status" => "gave_up",
               "reason" => "stuck",
               "run" => 0
             })
  end

  test "an owner's retry after an incompatible image releases the Hold and starts a new Run",
       ctx do
    assert {:ok, %WorkItemRunner{held: :image_incompatible}} =
             actual(ctx, %{"value" => "image_incompatible", "run" => 1, "reason" => "no arm64"})

    assert {:error, {:forbidden, _}} = Work.retry_runner(ctx.supplier, ctx.root, %{})

    assert {:ok, %Runner{hold: nil, run: 2}} =
             Work.retry_runner(ctx.owner, ctx.root, %{"reason" => "Rebuilt the image"})

    assert %WorkItemRunner{held: nil, run: 2} = row(ctx)
    assert {:error, :conflict} = Work.report_heartbeat(ctx.supplier, ctx.root, %{"run" => 1})

    assert {:error, {:rule, "You can only retry a held Work Item."}} =
             Work.retry_runner(ctx.owner, ctx.root, %{})
  end

  test "a silent runner is found, its Run replaced, and held after three findings", ctx do
    assert {:ok, _} = running(ctx, 0)
    assert :ok = RunnerWatch.sweep(since(ctx, 30), @silence)
    assert %WorkItemRunner{silences: 0, run: 0} = row(ctx)

    assert :ok = RunnerWatch.sweep(since(ctx, 61), @silence)
    assert %WorkItemRunner{silences: 1, run: 1, held: nil} = row(ctx)
    assert {:error, :conflict} = Work.report_heartbeat(ctx.supplier, ctx.root, %{"run" => 0})

    for run <- 1..2 do
      assert {:ok, _} = running(ctx, run)
      assert :ok = RunnerWatch.sweep(since(ctx, 61), @silence)
    end

    assert %WorkItemRunner{silences: 3, run: 3, held: :not_responding} = row(ctx)
  end

  test "a runner waiting on an Ask is not found", ctx do
    assert {:ok, _} = running(ctx, 0)

    assert {:ok, _} =
             Work.post_ask(ctx.supplier, ctx.root, %{"text" => "Which address?", "wait" => true})

    assert :ok = RunnerWatch.sweep(since(ctx, 3_600), @silence)
    assert %WorkItemRunner{silences: 0, run: 0} = row(ctx)
  end
end
