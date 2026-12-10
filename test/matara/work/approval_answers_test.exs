defmodule Matara.Work.ApprovalAnswersTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, EventStore, Revisions}
  alias Matara.Access.{Scope, Tokens}
  alias Matara.EventStore.Projection
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views.WorkOrderHistoryEntry

  @runtime %Scope{kind: :runtime}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    stranger = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Approvals"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name ->
      {:ok, station} =
        Revisions.create_station(owner, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })

      station
    end

    {lead, packer} = {station.("lead"), station.("packer")}

    {:ok, submitted} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = %Scope{kind: :runner, subject_id: root, station_id: lead.id, run: 1}

    {:ok, work_order} =
      Work.create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))

    %{
      owner: owner,
      member: member,
      stranger: stranger,
      work_order_id: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: %Scope{kind: :runner, subject_id: child, station_id: packer.id, run: 1}
    }
  end

  defp claim(runner, session, expected \\ 0) do
    Work.claim_approvals(runner, runner.subject_id, %{
      "runner_session_id" => session,
      "expected_epoch" => expected
    })
  end

  defp raise_request(runner, session \\ nil) do
    session = session || Ecto.UUID.generate()
    {:ok, _} = claim(runner, session)

    {:ok, :created, request} =
      Work.raise_approval_request(runner, runner.subject_id, %{
        "runner_session_id" => session,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })

    request
  end

  defp read(ctx, request), do: Work.get_approval_request(ctx.owner, request.id)

  defp settle(ctx) do
    {:ok, events} = EventStore.read(ctx.work_order_id)
    :ok = EventStore.await_projection(ctx.projection, ctx.work_order_id, length(events))
  end

  defp history(kind),
    do: Repo.all(from entry in WorkOrderHistoryEntry, where: entry.kind == ^kind)

  describe "a person" do
    test "lists the waiting requests in pages, newest last", ctx do
      first = raise_request(ctx.supplier)
      second = raise_request(ctx.packer)

      assert {:ok, %{data: [%{id: id}], next_after: cursor}} =
               Work.list_approval_requests(ctx.member, %{"limit" => "1"})

      assert id == first.id

      assert {:ok, %{data: [%{id: id}], next_after: nil}} =
               Work.list_approval_requests(ctx.member, %{"limit" => "1", "after" => cursor})

      assert id == second.id
    end

    test "lists the waiting requests of one Work Order", ctx do
      raise_request(ctx.supplier)

      assert {:ok, %{data: [_]}} =
               Work.list_approval_requests(ctx.member, %{"work_order_id" => ctx.work_order_id})

      assert {:ok, %{data: []}} =
               Work.list_approval_requests(ctx.member, %{
                 "work_order_id" => to_string(Matara.Work.Ids.new_work_order_id())
               })
    end

    test "does not list a request that left waiting", ctx do
      request = raise_request(ctx.supplier)
      {:ok, _} = Work.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:ok, %{data: []}} = Work.list_approval_requests(ctx.member, %{})
    end

    test "reads one", ctx do
      request = raise_request(ctx.supplier)
      assert {:ok, read} = Work.get_approval_request(ctx.member, request.id)
      assert Map.drop(read, [:station_id, :station_name]) == request
      assert read.station_name == "lead"
      assert {:error, :not_found} = Work.get_approval_request(ctx.member, "nope")
    end

    test "answers with an offered action, which writes a History entry", ctx do
      Work.subscribe_history(ctx.member, ctx.work_order_id)
      request = raise_request(ctx.supplier)

      assert {:ok, %{state: "answered", action: "allow_once", answered_by_user_id: user_id}} =
               Work.answer_approval_request(ctx.member, request.id, %{"action" => "allow_once"})

      assert user_id == ctx.member.subject_id

      assert [entry] = history("approval_request_answered")
      assert entry.actor["kind"] == "person"
      assert entry.detail["action"] == "allow_once"
      assert entry.detail["approval_request_id"] == request.id

      id = ctx.work_order_id
      assert_receive {:work_order_history, ^id}
      assert {:ok, 1} = Work.approval_revision(ctx.supplier, ctx.root)
    end

    test "may not answer with an action the request does not offer", ctx do
      request = raise_request(ctx.supplier)

      assert {:error, %Ecto.Changeset{}} =
               Work.answer_approval_request(ctx.member, request.id, %{
                 "action" => "allow_for_work_item"
               })

      assert {:ok, %{state: "waiting"}} = read(ctx, request)
    end
  end

  describe "only one answer or close wins:" do
    test "a request answered once is not answered again", ctx do
      request = raise_request(ctx.supplier)
      {:ok, _} = Work.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:error, {:rule, "ApprovalRequest was already answered"}} =
               Work.answer_approval_request(ctx.owner, request.id, %{"action" => "allow_once"})

      assert [_] = history("approval_request_answered")
    end

    test "a closed request is not answered", ctx do
      session = Ecto.UUID.generate()
      request = raise_request(ctx.supplier, session)

      {:ok, _} =
        Work.close_approval_request(ctx.supplier, ctx.root, request.id, %{
          "runner_session_id" => session
        })

      assert {:error, {:rule, "ApprovalRequest closed: callback lost"}} =
               Work.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})
    end

    test "an answered request is not closed", ctx do
      session = Ecto.UUID.generate()
      request = raise_request(ctx.supplier, session)
      {:ok, _} = Work.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:ok, %{state: "answered"}} =
               Work.close_approval_request(ctx.supplier, ctx.root, request.id, %{
                 "runner_session_id" => session
               })

      assert [] = history("approval_request_closed")
    end
  end

  describe "a waiting request is closed in the background when" do
    setup do
      projection = %{
        Projections.ApprovalClosing.projection()
        | name: "work_item_approval_closing_#{System.unique_integer([:positive])}"
      }

      start_supervised!({Projection, {projection, callers: [self()]}})
      %{projection: projection}
    end

    test "its Work Item ended", ctx do
      Work.subscribe_history(ctx.member, ctx.work_order_id)
      request = raise_request(ctx.packer)
      root_request = raise_request(ctx.supplier)
      {:ok, _} = Work.cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})
      settle(ctx)

      assert {:ok, %{state: "closed", close_reason: "item_ended"}} = read(ctx, request)
      assert {:ok, %{state: "waiting"}} = read(ctx, root_request)
      assert [entry] = history("approval_request_closed")
      assert entry.actor["kind"] == "system"
      assert entry.detail["close_reason"] == "item_ended"

      id = ctx.work_order_id
      assert_receive {:work_order_history, ^id}
    end

    test "its Work Order ended by cancelling", ctx do
      request = raise_request(ctx.packer)
      root_request = raise_request(ctx.supplier)
      {:ok, _} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      settle(ctx)

      for closed <- [request, root_request],
          do: assert({:ok, %{state: "closed", close_reason: "order_ended"}} = read(ctx, closed))

      assert [_, _] = history("approval_request_closed")
    end

    test "its Work Order ended by accepting the root", ctx do
      request = raise_request(ctx.packer)
      {:ok, _} = Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})
      {:ok, _} = Work.return_work_item(ctx.supplier, ctx.root, %{"result" => "Done"})
      {:ok, _} = Work.accept_work_item(ctx.member, ctx.root, %{})
      settle(ctx)

      assert {:ok, %{state: "closed", close_reason: "order_ended"}} = read(ctx, request)
    end
  end

  test "a request of an ended Work Item that is still waiting is not answered", ctx do
    request = raise_request(ctx.packer)
    {:ok, _} = Work.cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})

    assert {:ok, %{state: "waiting"}} = read(ctx, request)

    assert {:error, {:rule, "Work Item ended"}} =
             Work.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})
  end

  describe "a waiting request is closed when" do
    test "another session claimed the approvals of its Work Item", ctx do
      request = raise_request(ctx.supplier)
      Work.subscribe_history(ctx.member, ctx.work_order_id)
      {:ok, %{epoch: 2}} = claim(ctx.supplier, Ecto.UUID.generate(), 1)

      assert {:ok, %{state: "closed", close_reason: "session_lost"}} = read(ctx, request)
      assert [entry] = history("approval_request_closed")
      assert entry.actor["kind"] == "station"

      id = ctx.work_order_id
      assert_receive {:work_order_history, ^id}
    end

    test "its session released its claim", ctx do
      session = Ecto.UUID.generate()
      request = raise_request(ctx.supplier, session)

      :ok =
        Work.release_approvals(ctx.supplier, ctx.root, %{"runner_session_id" => session})

      assert {:ok, %{state: "closed", close_reason: "session_lost"}} = read(ctx, request)
    end

    test "the runner token of its Run was revoked", ctx do
      request = raise_request(ctx.supplier)
      other_item = raise_request(ctx.packer)

      {:ok, %{token: raw}} = Work.mint_runner_token(@runtime, ctx.root, %{"run" => 1})
      {:ok, token} = Tokens.fetch_by_raw(raw)
      {:ok, _} = Work.revoke_runner_token(ctx.owner, token)

      assert {:ok, %{state: "closed", close_reason: "session_lost"}} = read(ctx, request)
      assert {:ok, %{state: "waiting"}} = read(ctx, other_item)
    end
  end

  describe "who may" do
    test "a person answers the requests of the Work Orders they are the customer of", ctx do
      request = raise_request(ctx.supplier)

      assert {:ok, %{data: []}} = Work.list_approval_requests(ctx.stranger, %{})
      assert {:error, {:forbidden, message}} = Work.get_approval_request(ctx.stranger, request.id)

      assert message ==
               "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
                 "read ApprovalRequest #{request.id}."

      assert {:error, {:forbidden, message}} =
               Work.answer_approval_request(ctx.stranger, request.id, %{"action" => "reject"})

      assert message ==
               "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
                 "answer ApprovalRequest #{request.id}."

      missing = Ecto.UUID.generate()
      assert {:error, :not_found} = Work.get_approval_request(ctx.stranger, missing)
      assert {:error, :not_found} = Work.get_approval_request(ctx.stranger, "nope")

      assert {:error, :not_found} =
               Work.answer_approval_request(ctx.owner, missing, %{"action" => "reject"})

      assert {:ok, %{data: [_]}} = Work.list_approval_requests(ctx.owner, %{})

      assert {:ok, _} =
               Work.answer_approval_request(ctx.owner, request.id, %{"action" => "reject"})
    end

    test "no runner or runtime reads or answers them", ctx do
      request = raise_request(ctx.supplier)

      for scope <- [ctx.supplier, @runtime] do
        assert {:error, :forbidden} = Work.list_approval_requests(scope, %{})
        assert {:error, :forbidden} = Work.get_approval_request(scope, request.id)

        assert {:error, :forbidden} =
                 Work.answer_approval_request(scope, request.id, %{"action" => "reject"})

        assert {:error, :forbidden} =
                 Work.list_waiting_approval_requests(scope, request.work_order_id, %{})
      end
    end
  end
end
