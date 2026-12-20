defmodule Matara.Runtime.RunnersTest do
  use Matara.DataCase, async: true

  alias Ecto.Query.CastError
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

    {:ok, work_order, _version} = Work.submit_work_order(member, attrs)
    {:ok, other, _version} = Work.submit_work_order(member, attrs)

    %{
      owner: owner,
      member: member,
      floor: floor,
      work_order: work_order,
      root: to_string(work_order.root_work_item_id),
      other_root: to_string(other.root_work_item_id),
      supplier: supplier(work_order.root_work_item_id),
      other_supplier: supplier(other.root_work_item_id),
      station: station
    }
  end

  defp supplier(work_item_id), do: worker_scope(to_string(work_item_id))

  defp row(id), do: Repo.get(CurrentRun, id)

  defp version(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    length(recorded)
  end

  defp running(ctx, run),
    do: Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running", "run" => run})

  describe "report_heartbeat/3" do
    test "keeps the heartbeat in the Work Item's row and appends no event", ctx do
      before = version(ctx.work_order)

      assert {:ok, %CurrentRun{heard: %{"run" => 0, "at" => at}}} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 0})

      assert {:ok, _at, 0} = DateTime.from_iso8601(at)
      assert version(ctx.work_order) == before
    end

    test "refuses a heartbeat of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 2)

      assert {:error, :conflict} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 1})

      assert %{heard: nil} = row(ctx.root)

      assert {:ok, %{heard: %{"run" => 3}}} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 3})
    end

    test "needs a valid report", ctx do
      assert_raise CastError, fn ->
        Runtime.report_heartbeat(Scope.system(), "nope", %{"run" => 0})
      end

      assert {:error, %Ecto.Changeset{}} = Runtime.report_heartbeat(Scope.system(), ctx.root, %{})
      assert row(ctx.root) == nil
    end

    test "leaves an ended Work Item as it was", ctx do
      assert {:ok, _, _version} =
               Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

      assert {:ok, %CurrentRun{heard: nil}} =
               Runtime.report_heartbeat(Scope.system(), ctx.root, %{"run" => 0})

      assert row(ctx.root) == nil
    end
  end

  describe "park_runner/2 and clear_parked/2" do
    test "marks the runner parked in its Run until it asks for anything", ctx do
      assert {:ok, %{parked: %{"run" => 0, "since" => since}} = parked} =
               Runtime.park_runner(Scope.system(), ctx.root)

      assert CurrentRun.parked_since(parked) == since

      assert {:ok, %{parked: %{"since" => ^since}}} =
               Runtime.park_runner(Scope.system(), ctx.root)

      assert {:ok, moved_on} = running(ctx, 1)
      assert CurrentRun.parked_since(moved_on) == nil

      assert {:ok, %{parked: %{"run" => 1}}} = Runtime.park_runner(Scope.system(), ctx.root)
      assert {:ok, %{parked: nil}} = Runtime.clear_parked(Scope.system(), ctx.root)
      assert {:ok, %{parked: nil}} = Runtime.clear_parked(Scope.system(), ctx.root)
    end

    test "keeps a paused Work Item's runner parked", ctx do
      assert {:ok, _} = Runtime.park_runner(Scope.system(), ctx.root)
      Repo.update_all(where(WorkItem, id: ^ctx.root), set: [state: "paused"])

      assert {:ok, %{parked: %{"run" => 0}}} = Runtime.clear_parked(Scope.system(), ctx.root)
    end

    test "leaves an ended Work Item unparked", ctx do
      assert {:ok, _, _version} =
               Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})

      assert {:ok, %{parked: nil}} = Runtime.park_runner(Scope.system(), ctx.root)
    end
  end

  describe "report_state/3" do
    test "keeps when the Run started running", ctx do
      before = version(ctx.work_order)

      assert {:ok, %{run: 1, state: %{"value" => "running", "since" => since} = actual}} =
               running(ctx, 1)

      assert %{"run" => 1, "crashes" => 0, "waiting_for" => nil, "reason" => nil} = actual

      assert {:ok, %{state: %{"since" => ^since, "crashes" => 2}}} =
               Runtime.report_state(Scope.system(), ctx.root, %{
                 "value" => "running",
                 "run" => 1,
                 "crashes" => 2
               })

      assert {:ok, %{state: %{"since" => ^since, "crashes" => 2, "run" => 1}}} =
               Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running"})

      assert {:ok, %{run: 2, state: %{"since" => later}}} = running(ctx, 2)
      assert later != since

      assert {:ok, %{state: %{"value" => "image_incompatible", "reason" => "Too old"}}} =
               Runtime.report_state(Scope.system(), ctx.root, %{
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

    test "keeps a minted Run when a report has none", ctx do
      {:ok, _token} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 2})

      assert {:ok, %{run: 2}} =
               Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running"})

      assert {:error, :conflict} = running(ctx, 1)
    end

    test "needs a positive Run and a bounded reason for an image rejection", ctx do
      report = %{"value" => "image_incompatible", "run" => 3, "reason" => "Too old"}

      for {field, attrs} <- [
            {:run, Map.delete(report, "run")},
            {:run, %{report | "run" => 0}},
            {:run, %{report | "run" => "3"}},
            {:reason, Map.delete(report, "reason")},
            {:reason, %{report | "reason" => " \n"}},
            {:reason, %{report | "reason" => String.duplicate("é", 2_001)}},
            {:waiting_for, Map.put(report, "waiting_for", nil)},
            {:crashes, Map.put(report, "crashes", 0)}
          ] do
        assert {:error, changeset} = Runtime.report_state(Scope.system(), ctx.root, attrs)
        assert Map.has_key?(errors_on(changeset), field)
      end
    end

    test "repeats an identical image rejection without a new event", ctx do
      report = %{"value" => "image_incompatible", "run" => 1, "reason" => "Too old"}
      assert {:ok, first} = Runtime.report_state(Scope.system(), ctx.root, report)
      before = version(ctx.work_order)

      assert {:ok, ^first} = Runtime.report_state(Scope.system(), ctx.root, report)
      assert version(ctx.work_order) == before
    end

    test "needs a Work Item and a valid report", ctx do
      assert_raise CastError, fn ->
        Runtime.report_state(Scope.system(), "nope", %{"value" => "running"})
      end

      assert {:error, %Ecto.Changeset{} = changeset} =
               Runtime.report_state(Scope.system(), ctx.root, %{"value" => "waiting"})

      assert %{waiting_for: [_]} = errors_on(changeset)
    end
  end

  describe "report_session/3" do
    test "keeps the session status and since when it is reported again", ctx do
      report = %{"status" => "working", "run" => 0, "turn" => 1}

      assert {:ok, %{session: %{"status" => "working", "turn" => 1, "since" => since}}} =
               Runtime.report_session(Scope.system(), ctx.root, report)

      assert {:ok, %{session: %{"since" => ^since}}} =
               Runtime.report_session(Scope.system(), ctx.root, report)

      assert {:ok, %{session: %{"turn" => 2, "since" => later}}} =
               Runtime.report_session(Scope.system(), ctx.root, %{report | "turn" => 2})

      assert later != since
    end

    test "keeps the setup output of a runner that gave up", ctx do
      assert {:ok, runner} =
               Runtime.report_session(Scope.system(), ctx.root, %{
                 "status" => "gave_up",
                 "run" => 0,
                 "reason" => "Setup failed",
                 "setup_output" => "npm ERR!"
               })

      assert Runtime.setup_output(runner) == "npm ERR!"
      refute runner.setup_output_ciphertext =~ "npm"

      assert {:ok, runner} =
               Runtime.report_session(Scope.system(), ctx.root, %{"status" => "idle", "run" => 0})

      assert Runtime.setup_output(runner) == nil
    end

    test "reads a setup output that cannot be decrypted as nil", ctx do
      assert {:ok, runner} =
               Runtime.report_session(Scope.system(), ctx.root, %{
                 "status" => "gave_up",
                 "run" => 0,
                 "reason" => "Setup failed",
                 "setup_output" => "npm ERR!"
               })

      assert Runtime.setup_output(%{runner | setup_output_ciphertext: "corrupt"}) == nil
    end

    test "refuses a report of an earlier Run", ctx do
      assert {:ok, _} = running(ctx, 2)

      assert {:error, :conflict} =
               Runtime.report_session(Scope.system(), ctx.root, %{"status" => "idle", "run" => 1})
    end

    test "needs a valid report", ctx do
      report = %{"status" => "idle", "run" => 0}

      assert {:error, %Ecto.Changeset{} = changeset} =
               Runtime.report_session(
                 Scope.system(),
                 ctx.root,
                 Map.put(report, "setup_output", "x")
               )

      assert %{setup_output: [_]} = errors_on(changeset)
      assert row(ctx.root) == nil
    end
  end
end
