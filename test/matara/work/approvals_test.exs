defmodule Matara.Work.ApprovalsTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work
  alias Matara.Work.ApprovalRequest
  alias Matara.Work.Views.WorkOrderHistoryEntry

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Approvals"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      Revisions.create_station(owner, floor.default_revision_id, %{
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
      supplier: %Scope{kind: :runner, subject_id: root, station_id: station.id, run: 1},
      session: Ecto.UUID.generate()
    }
  end

  defp claim(ctx, session \\ nil, expected \\ 0),
    do:
      Work.claim_approvals(ctx.supplier, ctx.root, %{
        "runner_session_id" => session || ctx.session,
        "expected_epoch" => expected
      })

  defp raise_request(ctx, extra \\ %{}) do
    Work.raise_approval_request(
      ctx.supplier,
      ctx.root,
      Map.merge(
        %{
          "runner_session_id" => ctx.session,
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
    do: Repo.all(from entry in WorkOrderHistoryEntry, where: entry.kind == ^kind)

  describe "the claim" do
    test "is read as epoch 0 before any session claims it", ctx do
      assert {:ok, %{epoch: 0, runner_session_id: nil}} =
               Work.get_approval_claim(ctx.supplier, ctx.root)
    end

    test "a session claims it on the epoch it read", ctx do
      session = ctx.session
      assert {:ok, %{epoch: 1, runner_session_id: ^session}} = claim(ctx)

      assert {:ok, %{epoch: 1, runner_session_id: ^session}} =
               Work.get_approval_claim(ctx.supplier, ctx.root)
    end

    test "claiming again with the holding session returns the claim", ctx do
      {:ok, receipt} = claim(ctx)
      assert {:ok, ^receipt} = claim(ctx)
    end

    test "of two claims on the same epoch only the first wins", ctx do
      {:ok, _} = claim(ctx)

      assert {:error, {:rule, "Approval session was replaced"}} =
               claim(ctx, Ecto.UUID.generate(), 0)
    end

    test "a newer claim replaces the older session, whose commands are refused", ctx do
      {:ok, %{epoch: epoch}} = claim(ctx)
      newer = Ecto.UUID.generate()
      assert {:ok, %{epoch: 2, runner_session_id: ^newer}} = claim(ctx, newer, epoch)

      assert {:error, {:rule, "Approval session was replaced"}} = raise_request(ctx)

      assert {:error, {:rule, "Approval session was replaced"}} =
               Work.release_approvals(ctx.supplier, ctx.root, %{
                 "runner_session_id" => ctx.session
               })
    end

    test "is released by the session that holds it", ctx do
      {:ok, _} = claim(ctx)
      attrs = %{"runner_session_id" => ctx.session}

      assert :ok = Work.release_approvals(ctx.supplier, ctx.root, attrs)

      assert {:ok, %{epoch: 2, runner_session_id: nil}} =
               Work.get_approval_claim(ctx.supplier, ctx.root)

      assert {:error, {:rule, "Approval session was replaced"}} =
               Work.release_approvals(ctx.supplier, ctx.root, attrs)

      assert {:ok, %{epoch: 3}} = claim(ctx, Ecto.UUID.generate(), 2)
    end
  end

  describe "an ApprovalRequest" do
    setup ctx do
      {:ok, _} = claim(ctx)
      :ok
    end

    test "is raised waiting and writes a History entry", ctx do
      Work.subscribe_history(ctx.member, to_string(ctx.work_order.id))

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

    test "is read by the session that raised it", ctx do
      {:ok, :created, request} = raise_request(ctx)
      params = %{"runner_session_id" => ctx.session}

      assert {:ok, ^request} =
               Work.get_runner_approval_request(ctx.supplier, ctx.root, request.id, params)

      assert {:error, :not_found} =
               Work.get_runner_approval_request(
                 ctx.supplier,
                 ctx.root,
                 Ecto.UUID.generate(),
                 params
               )
    end

    test "is closed once, writing one History entry, and the revision grows", ctx do
      {:ok, :created, request} = raise_request(ctx)
      attrs = %{"runner_session_id" => ctx.session}
      assert {:ok, 0} = Work.approval_revision(ctx.supplier, ctx.root)

      assert {:ok, %{state: "closed", close_reason: "callback_lost"}} =
               Work.close_approval_request(ctx.supplier, ctx.root, request.id, attrs)

      assert {:ok, %{state: "closed"}} =
               Work.close_approval_request(ctx.supplier, ctx.root, request.id, attrs)

      assert [entry] = history("approval_request_closed")
      assert entry.detail["close_reason"] == "callback_lost"
      assert {:ok, 1} = Work.approval_revision(ctx.supplier, ctx.root)
    end

    test "that left waiting meanwhile is not closed again", ctx do
      {:ok, :created, request} = raise_request(ctx)

      Repo.update_all(from(r in ApprovalRequest, where: r.id == ^request.id),
        set: [state: "answered"]
      )

      assert {:ok, %{state: "answered"}} =
               Work.close_approval_request(ctx.supplier, ctx.root, request.id, %{
                 "runner_session_id" => ctx.session
               })

      assert [] = history("approval_request_closed")
    end
  end

  test "an untranslatable permission writes a History entry", ctx do
    {:ok, _} = claim(ctx)

    assert :ok =
             Work.record_untranslatable_permission(ctx.supplier, ctx.root, %{
               "runner_session_id" => ctx.session,
               "request_id" => Ecto.UUID.generate(),
               "tool_name" => "Bash"
             })

    assert [%{detail: %{"tool_name" => "Bash"}}] = history("approval_untranslatable")
  end

  test "every command is refused once the Work Item ended", ctx do
    {:ok, _} = claim(ctx)
    {:ok, :created, request} = raise_request(ctx)
    {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
    ended = {:error, {:rule, "Work Item ended"}}
    attrs = %{"runner_session_id" => ctx.session}

    assert ^ended = Work.get_approval_claim(ctx.supplier, ctx.root)
    assert ^ended = claim(ctx, Ecto.UUID.generate(), 1)
    assert ^ended = raise_request(ctx, %{"request_id" => Ecto.UUID.generate()})
    assert ^ended = Work.get_runner_approval_request(ctx.supplier, ctx.root, request.id, attrs)
    assert ^ended = Work.close_approval_request(ctx.supplier, ctx.root, request.id, attrs)
    assert ^ended = Work.approval_revision(ctx.supplier, ctx.root)
    assert ^ended = Work.release_approvals(ctx.supplier, ctx.root, attrs)
  end

  test "only the supplier of the Work Item may act on its approvals", ctx do
    other = %{ctx.supplier | station_id: Ecto.UUID.generate()}

    for scope <- [ctx.member, other] do
      assert {:error, {:forbidden, _}} = Work.get_approval_claim(scope, ctx.root)
      assert {:error, {:forbidden, message}} = Work.claim_approvals(scope, ctx.root, %{})

      assert message ==
               "Only the supplier of Work Item #{ctx.root} can claim the approvals of it."

      assert {:error, {:forbidden, _}} = Work.raise_approval_request(scope, ctx.root, %{})
      assert {:error, {:forbidden, _}} = Work.approval_revision(scope, ctx.root)
    end
  end
end
