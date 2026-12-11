defmodule Matara.Runtime.RunnersTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.Views.CurrentRun
  alias Matara.Work
  alias Matara.Work.Views.WorkItem
  alias Matara.Work.Views.WorkItemWanted

  @runtime %Scope{kind: :runtime}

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

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Deliver",
      "budget_nano" => 100
    }

    {:ok, work_order} = Work.submit_work_order(member, attrs)
    {:ok, other} = Work.submit_work_order(member, attrs)

    %{
      owner: owner,
      member: member,
      floor: floor,
      work_order: work_order,
      root: to_string(work_order.root_work_item_id),
      other_root: to_string(other.root_work_item_id),
      supplier: supplier(work_order.root_work_item_id, station.id),
      other_supplier: supplier(other.root_work_item_id, station.id),
      station: station
    }
  end

  defp supplier(work_item_id, station_id), do: worker_scope(to_string(work_item_id), station_id)

  defp row(id), do: Repo.get(CurrentRun, id)

  defp version(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    length(recorded)
  end

  defp running(ctx, run),
    do: Runtime.report_actual(@runtime, ctx.root, %{"value" => "running", "run" => run})

  describe "report_heartbeat/3" do
    test "keeps the heartbeat in the Work Item's row and appends no event", ctx do
      before = version(ctx.work_order)

      assert {:ok, %CurrentRun{heard: %{"run" => 0, "at" => at}, direct_heartbeat: true}} =
               Runtime.report_heartbeat(ctx.supplier, ctx.root, %{"run" => 0})

      assert {:ok, _at, 0} = DateTime.from_iso8601(at)
      assert version(ctx.work_order) == before
    end

    test "refuses a heartbeat of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 2)

      assert {:error, :conflict} =
               Runtime.report_heartbeat(ctx.supplier, ctx.root, %{"run" => 1})

      assert %{heard: nil} = row(ctx.root)

      assert {:ok, %{heard: %{"run" => 3}}} =
               Runtime.report_heartbeat(ctx.supplier, ctx.root, %{"run" => 3})
    end

    test "is only for the Work Item's own runner", ctx do
      assert {:error, {:forbidden, _}} =
               Runtime.report_heartbeat(ctx.other_supplier, ctx.root, %{"run" => 0})

      assert {:error, {:forbidden, _}} =
               Runtime.report_heartbeat(ctx.member, ctx.root, %{"run" => 0})

      assert {:error, :not_found} = Runtime.report_heartbeat(ctx.supplier, "nope", %{"run" => 0})
      assert {:error, %Ecto.Changeset{}} = Runtime.report_heartbeat(ctx.supplier, ctx.root, %{})
      assert row(ctx.root) == nil
    end

    test "leaves an ended Work Item as it was", ctx do
      assert {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

      assert {:ok, %CurrentRun{heard: nil}} =
               Runtime.report_heartbeat(ctx.supplier, ctx.root, %{"run" => 0})

      assert row(ctx.root) == nil
    end
  end

  describe "report_heartbeats/3" do
    test "keeps the heartbeats of the Floor's runners", ctx do
      {:ok, elsewhere} = CrossContext.create_floor(ctx.owner, %{"name" => "Elsewhere"})

      runners = [
        %{"work_item_id" => ctx.root, "run" => 0},
        %{"work_item_id" => ctx.other_root},
        %{"work_item_id" => "nope", "run" => 0}
      ]

      assert {:ok, %{}} =
               Runtime.report_heartbeats(@runtime, ctx.floor.id, %{"runners" => runners})

      assert %{heard: %{"run" => 0}, direct_heartbeat: false} = row(ctx.root)
      assert %{heard: %{"run" => nil}} = row(ctx.other_root)

      assert {:ok, %{}} =
               Runtime.report_heartbeats(@runtime, elsewhere.id, %{
                 "runners" => [%{"work_item_id" => ctx.root, "run" => 5}]
               })

      assert %{heard: %{"run" => 0}} = row(ctx.root)
    end

    test "skips earlier Runs and runners that report for themselves", ctx do
      assert {:ok, _} = running(ctx, 2)

      assert {:ok, _} =
               Runtime.report_heartbeat(ctx.other_supplier, ctx.other_root, %{"run" => 0})

      %{heard: own} = row(ctx.other_root)

      runners = [
        %{"work_item_id" => ctx.root, "run" => 1},
        %{"work_item_id" => ctx.other_root, "run" => 4}
      ]

      assert {:ok, %{}} =
               Runtime.report_heartbeats(@runtime, ctx.floor.id, %{"runners" => runners})

      assert %{heard: nil} = row(ctx.root)
      assert %{heard: ^own} = row(ctx.other_root)

      runners = [
        %{"work_item_id" => ctx.root, "run" => 1},
        %{"work_item_id" => ctx.root, "run" => 2}
      ]

      assert {:ok, %{}} =
               Runtime.report_heartbeats(@runtime, ctx.floor.id, %{"runners" => runners})

      assert %{heard: %{"run" => 2}} = row(ctx.root)
    end

    test "is only for the runtime and a Floor that exists", ctx do
      body = %{"runners" => [%{"work_item_id" => ctx.root, "run" => 0}]}

      assert {:error, :forbidden} = Runtime.report_heartbeats(ctx.supplier, ctx.floor.id, body)
      assert {:error, :forbidden} = Runtime.report_heartbeats(ctx.owner, ctx.floor.id, body)

      assert {:error, :not_found} =
               Runtime.report_heartbeats(@runtime, Ecto.UUID.generate(), body)

      assert {:error, :not_found} = Runtime.report_heartbeats(@runtime, "nope", body)

      assert {:error, %Ecto.Changeset{}} =
               Runtime.report_heartbeats(@runtime, ctx.floor.id, %{"runners" => "all"})

      assert row(ctx.root) == nil
    end
  end

  describe "park_runner/2 and clear_parked/2" do
    test "marks the runner parked in its Run until it asks for anything", ctx do
      assert {:ok, %{parked: %{"run" => 0, "since" => since}} = parked} =
               Runtime.park_runner(ctx.supplier, ctx.root)

      assert CurrentRun.parked_since(parked) == since
      assert {:ok, %{parked: %{"since" => ^since}}} = Runtime.park_runner(ctx.supplier, ctx.root)

      assert {:ok, moved_on} = running(ctx, 1)
      assert CurrentRun.parked_since(moved_on) == nil

      assert {:ok, %{parked: %{"run" => 1}}} = Runtime.park_runner(ctx.supplier, ctx.root)
      assert {:ok, %{parked: nil}} = Runtime.clear_parked(ctx.supplier, ctx.root)
      assert {:ok, %{parked: nil}} = Runtime.clear_parked(ctx.supplier, ctx.root)
    end

    test "keeps a paused Work Item's runner parked", ctx do
      assert {:ok, _} = Runtime.park_runner(ctx.supplier, ctx.root)
      item = Repo.get!(WorkItem, ctx.root)

      Repo.insert!(
        %WorkItemWanted{
          id: item.id,
          work_order_id: item.work_order_id,
          state: :paused,
          value: "idle",
          reason: "budget",
          since: DateTime.utc_now()
        },
        on_conflict: {:replace, [:state, :value, :reason]},
        conflict_target: :id
      )

      assert {:ok, %{parked: %{"run" => 0}}} = Runtime.clear_parked(ctx.supplier, ctx.root)
    end

    test "leaves an ended Work Item unparked", ctx do
      assert {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      assert {:ok, %{parked: nil}} = Runtime.park_runner(ctx.supplier, ctx.root)
    end

    test "is only for the Work Item's own runner", ctx do
      assert {:error, {:forbidden, _}} = Runtime.park_runner(ctx.other_supplier, ctx.root)
      assert {:error, {:forbidden, _}} = Runtime.clear_parked(ctx.member, ctx.root)
    end
  end

  describe "report_actual/3" do
    test "keeps when the Run started running", ctx do
      before = version(ctx.work_order)

      assert {:ok, %{run: 1, actual: %{"value" => "running", "since" => since} = actual}} =
               running(ctx, 1)

      assert %{"run" => 1, "crashes" => 0, "waiting_for" => nil, "reason" => nil} = actual

      assert {:ok, %{actual: %{"since" => ^since, "crashes" => 2}}} =
               Runtime.report_actual(@runtime, ctx.root, %{
                 "value" => "running",
                 "run" => 1,
                 "crashes" => 2
               })

      assert {:ok, %{actual: %{"since" => ^since, "crashes" => 2, "run" => 1}}} =
               Runtime.report_actual(@runtime, ctx.root, %{"value" => "running"})

      assert {:ok, %{run: 2, actual: %{"since" => later}}} = running(ctx, 2)
      assert later != since

      assert {:ok, %{actual: %{"value" => "image_incompatible", "reason" => "Too old"}}} =
               Runtime.report_actual(@runtime, ctx.root, %{
                 "value" => "image_incompatible",
                 "run" => 2,
                 "reason" => " Too old "
               })

      assert version(ctx.work_order) == before
    end

    test "refuses a report of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 3)
      assert {:error, :conflict} = running(ctx, 2)
      assert %{run: 3} = row(ctx.root)
    end

    test "is only for the runtime and valid reports", ctx do
      assert {:error, :forbidden} =
               Runtime.report_actual(ctx.supplier, ctx.root, %{"value" => "running"})

      assert {:error, :not_found} =
               Runtime.report_actual(@runtime, "nope", %{"value" => "running"})

      assert {:error, %Ecto.Changeset{} = changeset} =
               Runtime.report_actual(@runtime, ctx.root, %{"value" => "waiting"})

      assert %{waiting_for: [_]} = errors_on(changeset)
    end
  end

  describe "report_session/3" do
    test "keeps the session status and since when it is reported again", ctx do
      report = %{"status" => "working", "run" => 0, "turn" => 1}

      assert {:ok, %{session: %{"status" => "working", "turn" => 1, "since" => since}}} =
               Runtime.report_session(ctx.supplier, ctx.root, report)

      assert {:ok, %{session: %{"since" => ^since}}} =
               Runtime.report_session(ctx.supplier, ctx.root, report)

      assert {:ok, %{session: %{"turn" => 2, "since" => later}}} =
               Runtime.report_session(ctx.supplier, ctx.root, %{report | "turn" => 2})

      assert later != since
    end

    test "keeps the setup output of a runner that gave up", ctx do
      assert {:ok, runner} =
               Runtime.report_session(ctx.supplier, ctx.root, %{
                 "status" => "gave_up",
                 "run" => 0,
                 "reason" => "Setup failed",
                 "setup_output" => "npm ERR!"
               })

      assert CurrentRun.setup_output(runner) == "npm ERR!"
      refute runner.setup_output_ciphertext =~ "npm"

      assert {:ok, runner} =
               Runtime.report_session(ctx.supplier, ctx.root, %{"status" => "idle", "run" => 0})

      assert CurrentRun.setup_output(runner) == nil
    end

    test "refuses a report of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 2)

      assert {:error, :conflict} =
               Runtime.report_session(ctx.supplier, ctx.root, %{"status" => "idle", "run" => 1})
    end

    test "is only for the Work Item's own runner and valid reports", ctx do
      report = %{"status" => "idle", "run" => 0}

      assert {:error, {:forbidden, _}} =
               Runtime.report_session(ctx.other_supplier, ctx.root, report)

      assert {:error, %Ecto.Changeset{} = changeset} =
               Runtime.report_session(
                 ctx.supplier,
                 ctx.root,
                 Map.put(report, "setup_output", "x")
               )

      assert %{setup_output: [_]} = errors_on(changeset)
      assert row(ctx.root) == nil
    end
  end
end
