defmodule Matara.Runtime.ApprovalAnswersTest do
  use Matara.DataCase, async: true

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Access.Tokens
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.EventHandlers.ApprovalClosing
  alias Matara.Work

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    stranger = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Approvals"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name ->
      {:ok, station} =
        ByID.create_station(owner, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })

      station
    end

    Enum.each(["lead", "packer"], station)

    {:ok, submitted, _version} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root)

    {:ok, work_order, _version} =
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
      packer: worker_scope(child)
    }
  end

  defp raise_request(runner) do
    record_run(runner.subject_id)

    {:ok, :created, request} =
      Runtime.raise_approval_request(Scope.system(), runner.subject_id, %{
        "run" => 1,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })

    request
  end

  defp read(ctx, request), do: {:ok, Runtime.get_approval_request!(ctx.owner, request.id)}

  defp settle(ctx) do
    {:ok, events} = EventStore.read(ctx.work_order_id)
    :ok = EventStore.await_subscriber(ctx.handler, ctx.work_order_id, length(events))
  end

  defp history(kind),
    do:
      Repo.all(
        from entry in Matara.Runtime.Views.ApprovalHistoryEntry, where: entry.kind == ^kind
      )

  describe "a user" do
    test "lists the waiting requests in pages, newest last", ctx do
      first = raise_request(ctx.supplier)
      second = raise_request(ctx.packer)

      assert {:ok, %{data: [%{id: id}], next_after: cursor}} =
               Runtime.list_approval_requests(ctx.member, %{"limit" => "1"})

      assert id == first.id

      assert {:ok, %{data: [%{id: id}], next_after: nil}} =
               Runtime.list_approval_requests(ctx.member, %{"limit" => "1", "after" => cursor})

      assert id == second.id
    end

    test "lists the waiting requests of one Work Order", ctx do
      raise_request(ctx.supplier)

      assert {:ok, %{data: [_]}} =
               Runtime.list_approval_requests(ctx.member, %{"work_order_id" => ctx.work_order_id})

      assert {:ok, %{data: []}} =
               Runtime.list_approval_requests(ctx.member, %{
                 "work_order_id" => to_string(Matara.Ids.new_work_order_id())
               })
    end

    test "does not list a request that left waiting", ctx do
      request = raise_request(ctx.supplier)
      {:ok, _} = Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:ok, %{data: []}} = Runtime.list_approval_requests(ctx.member, %{})
    end

    test "reads one", ctx do
      request = raise_request(ctx.supplier)
      assert read = Runtime.get_approval_request!(ctx.member, request.id)
      assert Map.drop(read, [:station_id, :station_name]) == request
      assert read.station_name == "lead"

      assert_raise CastError, fn ->
        Runtime.get_approval_request!(ctx.member, "nope")
      end
    end

    test "answers with an offered action, which writes a History entry", ctx do
      CrossContext.subscribe_history(ctx.member, ctx.work_order_id)
      request = raise_request(ctx.supplier)

      assert {:ok, %{state: "answered", action: "allow_once", answered_by_user_id: user_id}} =
               Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "allow_once"})

      assert user_id == ctx.member.subject_id

      assert [entry] = history("approval_request_answered")
      assert entry.actor["kind"] == "user"
      assert entry.detail["action"] == "allow_once"
      assert entry.detail["approval_request_id"] == request.id

      id = ctx.work_order_id
      assert_receive {:work_order_history, ^id}
      assert {:ok, 1} = Runtime.approval_revision(ctx.supplier, ctx.root)
    end

    test "may not answer with an action the request does not offer", ctx do
      request = raise_request(ctx.supplier)

      assert {:error, %Ecto.Changeset{}} =
               Runtime.answer_approval_request(ctx.member, request.id, %{
                 "action" => "allow_for_work_item"
               })

      assert {:ok, %{state: "waiting"}} = read(ctx, request)
    end
  end

  describe "only one answer or close wins:" do
    test "a request answered once is not answered again", ctx do
      request = raise_request(ctx.supplier)
      {:ok, _} = Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:error, {:rule, "ApprovalRequest was already answered"}} =
               Runtime.answer_approval_request(ctx.owner, request.id, %{"action" => "allow_once"})

      assert [_] = history("approval_request_answered")
    end

    test "a closed request is not answered", ctx do
      request = raise_request(ctx.supplier)

      {:ok, _} =
        Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert {:error, {:rule, "ApprovalRequest closed: callback lost"}} =
               Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})
    end

    test "an answered request is not closed", ctx do
      request = raise_request(ctx.supplier)
      {:ok, _} = Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:ok, %{state: "answered"}} =
               Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert [] = history("approval_request_closed")
    end
  end

  describe "a waiting request is closed in the background when" do
    setup do
      handler = %{
        ApprovalClosing.event_handler()
        | name: "work_item_approval_closing_#{System.unique_integer([:positive])}"
      }

      start_supervised!(EventStore.subscriber_spec(handler, callers: [self()]))
      %{handler: handler}
    end

    test "its Work Item ended", ctx do
      CrossContext.subscribe_history(ctx.member, ctx.work_order_id)
      request = raise_request(ctx.packer)
      root_request = raise_request(ctx.supplier)
      {:ok, _, _version} = Work.cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})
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
      {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      settle(ctx)

      for closed <- [request, root_request],
          do: assert({:ok, %{state: "closed", close_reason: "order_ended"}} = read(ctx, closed))

      assert [_, _] = history("approval_request_closed")

      [ApprovalClosing.event_handler()]
      |> Matara.WorkSubscribers.start()
      |> Matara.WorkSubscribers.settle()

      assert [_, _] = history("approval_request_closed")
    end

    test "its Work Order ended by accepting the root", ctx do
      request = raise_request(ctx.packer)

      {:ok, _, _version} =
        Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})

      {:ok, _, _version} = Work.return_work_item(ctx.supplier, ctx.root, %{"result" => "Done"})
      settle(ctx)

      assert {:ok, %{state: "waiting"}} = read(ctx, request)

      {:ok, _, _version} = Work.accept_work_item(ctx.member, ctx.root, %{})
      settle(ctx)

      assert {:ok, %{state: "closed", close_reason: "order_ended"}} = read(ctx, request)
    end
  end

  test "a request of an ended Work Item that is still waiting is not answered", ctx do
    request = raise_request(ctx.packer)
    {:ok, _, _version} = Work.cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})

    assert {:ok, %{state: "waiting"}} = read(ctx, request)

    assert {:error, {:rule, "Work Item ended"}} =
             Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})
  end

  describe "a waiting request is closed when" do
    test "a newer Run of its Work Item got its runner token", ctx do
      request = raise_request(ctx.supplier)
      other_item = raise_request(ctx.packer)
      CrossContext.subscribe_history(ctx.member, ctx.work_order_id)
      {:ok, _} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 2})
      assert %{success: 1} = Oban.drain_queue(queue: :default, with_safety: false)

      assert {:ok, %{state: "closed", close_reason: "session_lost"}} = read(ctx, request)
      assert {:ok, %{state: "waiting"}} = read(ctx, other_item)
      assert [entry] = history("approval_request_closed")
      assert entry.actor["kind"] == "system"

      id = ctx.work_order_id
      assert_receive {:work_order_history, ^id}
    end

    test "the runner token of its Run was revoked", ctx do
      request = raise_request(ctx.supplier)
      other_item = raise_request(ctx.packer)

      {:ok, %{token: raw}} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 1})
      {:ok, token} = Tokens.fetch_by_raw(raw)
      {:ok, _} = Runtime.revoke_runner_token(ctx.owner, token)

      assert {:ok, %{state: "closed", close_reason: "session_lost"}} = read(ctx, request)
      assert {:ok, %{state: "waiting"}} = read(ctx, other_item)
    end
  end

  describe "who may" do
    test "a user answers the requests of the Work Orders they are the customer of", ctx do
      request = raise_request(ctx.supplier)

      assert {:ok, %{data: []}} = Runtime.list_approval_requests(ctx.stranger, %{})

      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_approval_request!(ctx.stranger, request.id)
      end

      assert {:error, {:forbidden, message}} =
               Runtime.answer_approval_request(ctx.stranger, request.id, %{"action" => "reject"})

      assert message ==
               "Only the customer of Work Order #{request.work_order_id} or an owner can " <>
                 "answer Approval Request #{request.id}."

      missing = Ecto.UUID.generate()

      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_approval_request!(ctx.stranger, missing)
      end

      assert_raise CastError, fn ->
        Runtime.get_approval_request!(ctx.stranger, "nope")
      end

      assert {:error, :not_found} =
               Runtime.answer_approval_request(ctx.owner, missing, %{"action" => "reject"})

      assert {:ok, %{data: [_]}} = Runtime.list_approval_requests(ctx.owner, %{})

      assert {:ok, _} =
               Runtime.answer_approval_request(ctx.owner, request.id, %{"action" => "reject"})
    end

    test "no runner reads or answers them", ctx do
      request = raise_request(ctx.supplier)

      assert {:error, :forbidden} = Runtime.list_approval_requests(ctx.supplier, %{})

      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_approval_request!(ctx.supplier, request.id)
      end

      assert {:error, :forbidden} =
               Runtime.answer_approval_request(ctx.supplier, request.id, %{"action" => "reject"})

      assert {:error, :forbidden} =
               Runtime.list_waiting_approval_requests(ctx.supplier, request.work_order_id, %{})
    end
  end
end
