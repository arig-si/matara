defmodule Matara.Runtime.UseCases.ApprovalsTest do
  use Matara.DataCase, async: true

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Runtime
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

  defp waiting_request(worker), do: approval_request_fixture(worker.subject_id)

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
      request =
        approval_request_fixture(ctx.root, %{state: "closed", close_reason: "callback_lost"})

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

    test "no worker reads or answers them", ctx do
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
