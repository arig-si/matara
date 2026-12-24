defmodule Matara.Runtime.UseCases.ApprovalsTest do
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
  alias Matara.Runtime.ApprovalRequest
  alias Matara.Runtime.EventHandlers.ApprovalClosing

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    stranger = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Approval answers"})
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
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root)

    {:ok, work_order, _version} =
      create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))

    {:ok, _current_run} =
      Runtime.report_state(Scope.system(), root, %{"value" => "running", "run" => 1})

    %{
      owner: owner,
      member: member,
      stranger: stranger,
      work_order: submitted,
      work_order_id: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: worker_scope(child)
    }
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

  defp waiting_request(runner) do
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

    :ok =
      EventStore.await_subscriber(
        EventStore.in_sandbox(ctx.handler),
        ctx.work_order_id,
        length(events)
      )
  end

  defp history(kind),
    do:
      Repo.all(
        from entry in Matara.Runtime.Views.ApprovalHistoryEntry, where: entry.kind == ^kind
      )

  describe "raise_approval_request/3" do
    test "raises a waiting request and writes a History entry", ctx do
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

    test "gives the stored request when it is raised again", ctx do
      {:ok, :created, request} = raise_request(ctx)

      assert {:ok, :existing, ^request} = raise_request(ctx, %{"title" => "Other"})
      assert Repo.aggregate(ApprovalRequest, :count) == 1
      assert [_] = history("approval_request_raised")
    end

    test "refuses offered actions that lack reject", ctx do
      assert {:error, %Ecto.Changeset{}} =
               raise_request(ctx, %{"offered_actions" => ["allow_once"]})
    end

    test "refuses a Run that does not fit a bigint", ctx do
      assert {:error, %Ecto.Changeset{}} =
               raise_request(ctx, %{"run" => 9_223_372_036_854_775_808})
    end

    test "closes the waiting requests of older Runs when a newer Run raises one", ctx do
      {:ok, :created, older} = raise_request(ctx)
      report_running(ctx, 2)
      other = %{"request_id" => Ecto.UUID.generate()}
      assert {:ok, :created, %{run: 2}} = raise_request(ctx, Map.put(other, "run", 2))

      assert %{state: "closed", close_reason: "session_lost"} =
               Repo.get!(ApprovalRequest, older.id)

      assert [entry] = history("approval_request_closed")
      assert entry.actor["kind"] == "station"
    end

    test "refuses an older Run once the Runtime recorded a newer one", ctx do
      report_running(ctx, 2)

      assert {:error, {:rule, "Approval run ended"}} = raise_request(ctx)
      assert {:ok, :created, _} = raise_request(ctx, %{"run" => 2})
    end
  end

  describe "fetch_runner_approval_request/4" do
    test "gives a request to the Run that raised it", ctx do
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

    test "does not give a newer Run the requests of an older one", ctx do
      {:ok, :created, older} = raise_request(ctx)
      report_running(ctx, 2)

      assert {:error, :not_found} =
               Runtime.fetch_runner_approval_request(Scope.system(), ctx.root, older.id, %{
                 "run" => "2"
               })
    end
  end

  describe "close_approval_request/4" do
    test "closes a request once, writing one History entry, and the revision grows", ctx do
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

    test "does not close a request that left waiting meanwhile", ctx do
      {:ok, :created, request} = raise_request(ctx)

      Repo.update_all(from(r in ApprovalRequest, where: r.id == ^request.id),
        set: [state: "answered"]
      )

      assert {:ok, %{state: "answered"}} =
               Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert [] = history("approval_request_closed")
    end

    test "does not close an answered request", ctx do
      request = waiting_request(ctx.supplier)
      {:ok, _} = Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:ok, %{state: "answered"}} =
               Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert [] = history("approval_request_closed")
    end
  end

  describe "record_untranslatable_permission/3" do
    test "writes a History entry", ctx do
      assert :ok =
               Runtime.record_untranslatable_permission(Scope.system(), ctx.root, %{
                 "run" => 1,
                 "request_id" => Ecto.UUID.generate(),
                 "tool_name" => "Bash"
               })

      assert [%{detail: %{"tool_name" => "Bash"}}] = history("approval_untranslatable")
    end
  end

  describe "approval_revision/2" do
    test "is read only by the supplier of the Work Item", ctx do
      other = stranger_scope(ctx.root)

      for scope <- [ctx.member, other] do
        assert {:error, {:forbidden, message}} = Runtime.approval_revision(scope, ctx.root)

        assert message ==
                 "Only the Runner of Work Item #{ctx.root} can read the approval revision of it."
      end
    end
  end

  describe "list_approval_requests/2" do
    test "lists the waiting requests in pages, newest last", ctx do
      first = waiting_request(ctx.supplier)
      second = waiting_request(ctx.packer)

      assert {:ok, %{data: [%{id: id}], next_after: cursor}} =
               Runtime.list_approval_requests(ctx.member, %{"limit" => "1"})

      assert id == first.id

      assert {:ok, %{data: [%{id: id}], next_after: nil}} =
               Runtime.list_approval_requests(ctx.member, %{"limit" => "1", "after" => cursor})

      assert id == second.id
    end

    test "lists the waiting requests of one Work Order", ctx do
      waiting_request(ctx.supplier)

      assert {:ok, %{data: [_]}} =
               Runtime.list_approval_requests(ctx.member, %{"work_order_id" => ctx.work_order_id})

      assert {:ok, %{data: []}} =
               Runtime.list_approval_requests(ctx.member, %{
                 "work_order_id" => to_string(Matara.Ids.new_work_order_id())
               })
    end

    test "does not list a request that left waiting", ctx do
      request = waiting_request(ctx.supplier)
      {:ok, _} = Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:ok, %{data: []}} = Runtime.list_approval_requests(ctx.member, %{})
    end
  end

  describe "get_approval_request!/2" do
    test "reads one", ctx do
      request = waiting_request(ctx.supplier)
      assert read = Runtime.get_approval_request!(ctx.member, request.id)
      assert %{read | station_name: nil} == request
      assert read.station_name == "lead"

      assert_raise CastError, fn ->
        Runtime.get_approval_request!(ctx.member, "nope")
      end
    end
  end

  describe "answer_approval_request/3" do
    test "answers with an offered action, which writes a History entry", ctx do
      CrossContext.subscribe_history(ctx.member, ctx.work_order_id)
      request = waiting_request(ctx.supplier)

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
      request = waiting_request(ctx.supplier)

      assert {:error, %Ecto.Changeset{}} =
               Runtime.answer_approval_request(ctx.member, request.id, %{
                 "action" => "allow_for_work_item"
               })

      assert {:ok, %{state: "waiting"}} = read(ctx, request)
    end

    test "does not answer a request answered once", ctx do
      request = waiting_request(ctx.supplier)
      {:ok, _} = Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})

      assert {:error, {:rule, "ApprovalRequest was already answered"}} =
               Runtime.answer_approval_request(ctx.owner, request.id, %{"action" => "allow_once"})

      assert [_] = history("approval_request_answered")
    end

    test "does not answer a closed request", ctx do
      request = waiting_request(ctx.supplier)

      {:ok, _} =
        Runtime.close_approval_request(Scope.system(), ctx.root, request.id, %{"run" => 1})

      assert {:error, {:rule, "ApprovalRequest closed: callback lost"}} =
               Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})
    end

    test "does not answer a waiting request of an ended Work Item", ctx do
      request = waiting_request(ctx.packer)
      {:ok, _, _version} = cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})

      assert {:ok, %{state: "waiting"}} = read(ctx, request)

      assert {:error, {:rule, "Work Item ended"}} =
               Runtime.answer_approval_request(ctx.member, request.id, %{"action" => "reject"})
    end
  end

  describe "the commands of a Run" do
    test "are fenced for older Runs once a newer Run raises", ctx do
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

    test "are refused for a Run until the Runtime recorded it", ctx do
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

    test "are refused once the Work Item ended", ctx do
      {:ok, :created, request} = raise_request(ctx)
      {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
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
  end

  describe "a waiting request is closed in the background when" do
    setup do
      handler = %{
        ApprovalClosing.event_handler()
        | name: "work_item_approval_closing_#{System.unique_integer([:positive])}"
      }

      start_supervised!(
        EventStore.subscriber_spec(EventStore.in_sandbox(handler), callers: [self()])
      )

      %{handler: handler}
    end

    test "its Work Item ended", ctx do
      CrossContext.subscribe_history(ctx.member, ctx.work_order_id)
      request = waiting_request(ctx.packer)
      root_request = waiting_request(ctx.supplier)
      {:ok, _, _version} = cancel_work_item(ctx.supplier, ctx.child, %{"reason" => "Late"})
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
      request = waiting_request(ctx.packer)
      root_request = waiting_request(ctx.supplier)
      {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      settle(ctx)

      for closed <- [request, root_request],
          do: assert({:ok, %{state: "closed", close_reason: "order_ended"}} = read(ctx, closed))

      assert [_, _] = history("approval_request_closed")

      Matara.WorkSubscribers.run([ApprovalClosing.event_handler()])
      assert [_, _] = history("approval_request_closed")
    end

    test "its Work Order ended by accepting the root", ctx do
      request = waiting_request(ctx.packer)

      {:ok, _, _version} =
        commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})

      {:ok, _, _version} = return_work_item(ctx.supplier, ctx.root, %{"result" => "Done"})
      settle(ctx)

      assert {:ok, %{state: "waiting"}} = read(ctx, request)

      {:ok, _, _version} = accept_work_item(ctx.member, ctx.root, %{})
      settle(ctx)

      assert {:ok, %{state: "closed", close_reason: "order_ended"}} = read(ctx, request)
    end
  end

  describe "a waiting request is closed when" do
    test "a newer Run of its Work Item got its runner token", ctx do
      request = waiting_request(ctx.supplier)
      other_item = waiting_request(ctx.packer)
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

    test "a newer Run of its Work Item got its runner token, in the background", ctx do
      {:ok, :created, older} = raise_request(ctx)
      assert {:ok, _token} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 2})

      assert %{state: "waiting"} = Repo.get!(ApprovalRequest, older.id)
      assert %{success: 1} = Oban.drain_queue(queue: :default, with_safety: false)

      assert %{state: "closed", close_reason: "session_lost"} =
               Repo.get!(ApprovalRequest, older.id)

      assert [entry] = history("approval_request_closed")
      assert entry.actor["kind"] == "system"
    end

    test "the runner token of its Run was revoked", ctx do
      request = waiting_request(ctx.supplier)
      other_item = waiting_request(ctx.packer)

      {:ok, %{token: raw}} = Runtime.mint_runner_token(Scope.system(), ctx.root, %{"run" => 1})
      {:ok, token} = Tokens.fetch_by_raw(raw)
      {:ok, _} = Runtime.revoke_runner_token(ctx.owner, token)

      assert {:ok, %{state: "closed", close_reason: "session_lost"}} = read(ctx, request)
      assert {:ok, %{state: "waiting"}} = read(ctx, other_item)
    end
  end

  describe "who may" do
    test "a user answers the requests of the Work Orders they are the customer of", ctx do
      request = waiting_request(ctx.supplier)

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
      request = waiting_request(ctx.supplier)

      assert {:error, :forbidden} = Runtime.list_approval_requests(ctx.supplier, %{})

      assert_raise Ecto.NoResultsError, fn ->
        Runtime.get_approval_request!(ctx.supplier, request.id)
      end

      assert {:error, :forbidden} =
               Runtime.answer_approval_request(ctx.supplier, request.id, %{"action" => "reject"})
    end
  end
end
