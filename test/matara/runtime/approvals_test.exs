defmodule Matara.Runtime.ApprovalsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.ApprovalRequest
  alias Matara.Work

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Approvals"})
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
      owner: owner,
      member: member,
      work_order: work_order,
      root: root,
      supplier: worker_scope(root)
    }
  end

  setup ctx do
    {:ok, _current_run} =
      Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running", "run" => 1})

    :ok
  end

  defp report_running(ctx, run),
    do:
      {:ok, _} =
        Runtime.report_state(Scope.system(), ctx.root, %{"value" => "running", "run" => run})

  defp raise_request(ctx, extra \\ %{}) do
    Runtime.raise_approval_request(
      Scope.system(),
      ctx.root,
      Map.merge(
        %{
          "run" => 1,
          "request_id" => ctx[:request_id] || "0193a5c0-0000-7000-8000-000000000001",
          "tool_name" => "Bash",
          "title" => "Run the tests",
          "offered_actions" => ["allow_once", "reject"],
          "arguments" => %{"command" => "mix test"}
        },
        extra
      )
    )
  end

  defp history(kind),
    do:
      Repo.all(
        from entry in Matara.Runtime.Views.ApprovalHistoryEntry, where: entry.kind == ^kind
      )

  describe "a newer Run" do
    test "closes the waiting requests of older Runs when it raises one", ctx do
      {:ok, :created, older} = raise_request(ctx)
      report_running(ctx, 2)
      other = %{"request_id" => Ecto.UUID.generate()}
      assert {:ok, :created, %{run: 2}} = raise_request(ctx, Map.put(other, "run", 2))

      assert %{state: "closed", close_reason: "session_lost"} =
               Repo.get!(ApprovalRequest, older.id)

      assert [entry] = history("approval_request_closed")
      assert entry.actor["kind"] == "station"
    end

    test "fences the commands of older Runs", ctx do
      {:ok, :created, older} = raise_request(ctx)
      report_running(ctx, 2)

      {:ok, :created, _} = raise_request(ctx, %{"request_id" => Ecto.UUID.generate(), "run" => 2})
      fenced = {:error, {:rule, "Approval run ended"}}

      assert ^fenced = raise_request(ctx, %{"request_id" => Ecto.UUID.generate()})

      assert ^fenced =
               Runtime.fetch_runner_approval_request(Scope.system(), ctx.root, older.id, %{
                 "run" => "1"
               })

      assert ^fenced =
               Runtime.close_approval_request(Scope.system(), ctx.root, older.id, %{"run" => 1})

      assert ^fenced =
               Runtime.record_untranslatable_permission(Scope.system(), ctx.root, %{
                 "run" => 1,
                 "request_id" => Ecto.UUID.generate(),
                 "tool_name" => "Bash"
               })
    end

    test "recorded by the Runtime fences the older Runs before it raises", ctx do
      report_running(ctx, 2)

      assert {:error, {:rule, "Approval run ended"}} = raise_request(ctx)
      assert {:ok, :created, _} = raise_request(ctx, %{"run" => 2})
    end

    test "is refused until the Runtime recorded it", ctx do
      {:ok, :created, older} = raise_request(ctx)
      early = {:error, {:rule, "Approval run is not running yet"}}
      huge = %{"request_id" => Ecto.UUID.generate(), "run" => 9_000_000_000}

      assert ^early = raise_request(ctx, huge)

      assert ^early =
               Runtime.close_approval_request(Scope.system(), ctx.root, older.id, %{"run" => 2})

      assert ^early =
               Runtime.fetch_runner_approval_request(Scope.system(), ctx.root, older.id, %{
                 "run" => "2"
               })

      assert %{state: "waiting"} = Repo.get!(ApprovalRequest, older.id)
      assert {:ok, :existing, _} = raise_request(ctx)
    end

    test "is refused when it does not fit a bigint", ctx do
      assert {:error, %Ecto.Changeset{}} =
               raise_request(ctx, %{"run" => 9_223_372_036_854_775_808})
    end

    test "closes the waiting requests of older Runs in the background", ctx do
      {:ok, :created, older} = raise_request(ctx)
      assert {:ok, _token} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 2})

      assert %{state: "waiting"} = Repo.get!(ApprovalRequest, older.id)
      assert %{success: 1} = Oban.drain_queue(queue: :default, with_safety: false)

      assert %{state: "closed", close_reason: "session_lost"} =
               Repo.get!(ApprovalRequest, older.id)

      assert [entry] = history("approval_request_closed")
      assert entry.actor["kind"] == "system"
    end

    test "does not see the requests of another Run", ctx do
      {:ok, :created, older} = raise_request(ctx)
      report_running(ctx, 2)

      assert {:error, :not_found} =
               Runtime.fetch_runner_approval_request(Scope.system(), ctx.root, older.id, %{
                 "run" => "2"
               })
    end
  end

  describe "an ApprovalRequest" do
    test "is raised waiting and writes a History entry", ctx do
      CrossContext.subscribe_history(ctx.member, to_string(ctx.work_order.id))

      assert {:ok, :created, request} = raise_request(ctx)

      assert %{
               state: "waiting",
               tool_name: "Bash",
               offered_actions: ["allow_once", "reject"],
               arguments: %{"command" => "mix test"},
               attempt: 1,
               run: 1
             } = request

      assert [entry] = history("approval_request_raised")
      assert entry.actor["kind"] == "station"
      assert entry.detail["approval_request_id"] == request.id
      assert entry.detail["tool_name"] == "Bash"

      id = to_string(ctx.work_order.id)
      assert_receive {:work_order_history, ^id}
    end

    test "raised again returns the stored one", ctx do
      {:ok, :created, request} = raise_request(ctx)

      assert {:ok, :existing, ^request} = raise_request(ctx, %{"title" => "Other"})
      assert Repo.aggregate(ApprovalRequest, :count) == 1
      assert [_] = history("approval_request_raised")
    end

    test "is refused with offered actions that lack reject", ctx do
      assert {:error, %Ecto.Changeset{}} =
               raise_request(ctx, %{"offered_actions" => ["allow_once"]})
    end

    test "is read by the Run that raised it", ctx do
      {:ok, :created, request} = raise_request(ctx)

      assert {:ok, ^request} =
               Runtime.fetch_runner_approval_request(Scope.system(), ctx.root, request.id, %{
                 "run" => "1"
               })

      assert {:error, :not_found} =
               Runtime.fetch_runner_approval_request(
                 Scope.system(),
                 ctx.root,
                 Ecto.UUID.generate(),
                 %{"run" => "1"}
               )
    end

    test "is closed once, writing one History entry, and the revision grows", ctx do
      {:ok, :created, request} = raise_request(ctx)
      assert {:ok, 0} = Runtime.approval_revision(ctx.supplier, ctx.root)

      assert {:ok, %{state: "closed", close_reason: "callback_lost"}} =
               Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert {:ok, %{state: "closed"}} =
               Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert [entry] = history("approval_request_closed")
      assert entry.detail["close_reason"] == "callback_lost"
      assert {:ok, 1} = Runtime.approval_revision(ctx.supplier, ctx.root)
    end

    test "that left waiting meanwhile is not closed again", ctx do
      {:ok, :created, request} = raise_request(ctx)

      Repo.update_all(from(r in ApprovalRequest, where: r.id == ^request.id),
        set: [state: "answered"]
      )

      assert {:ok, %{state: "answered"}} =
               Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert [] = history("approval_request_closed")
    end
  end

  test "an untranslatable permission writes a History entry", ctx do
    assert :ok =
             Runtime.record_untranslatable_permission(Scope.system(), ctx.root, %{
               "run" => 1,
               "request_id" => Ecto.UUID.generate(),
               "tool_name" => "Bash"
             })

    assert [%{detail: %{"tool_name" => "Bash"}}] = history("approval_untranslatable")
  end

  test "every command is refused once the Work Item ended", ctx do
    {:ok, :created, request} = raise_request(ctx)
    {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
    ended = {:error, {:rule, "Work Item ended"}}

    assert ^ended = raise_request(ctx, %{"request_id" => Ecto.UUID.generate()})

    assert ^ended =
             Runtime.fetch_runner_approval_request(Scope.system(), ctx.root, request.id, %{
               "run" => "1"
             })

    assert ^ended =
             Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

    assert ^ended = Runtime.approval_revision(ctx.supplier, ctx.root)
  end

  test "only the supplier of the Work Item may read its approval revision", ctx do
    other = stranger_scope(ctx.root)

    for scope <- [ctx.member, other] do
      assert {:error, {:forbidden, message}} = Runtime.approval_revision(scope, ctx.root)

      assert message ==
               "Only the Runner of Work Item #{ctx.root} can read the approval revision of it."
    end
  end
end
