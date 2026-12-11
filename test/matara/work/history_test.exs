defmodule Matara.Work.HistoryTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.EventStore.Subscriber
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.History
  alias Matara.Work.Ids
  alias Matara.Work.Projections
  alias Matara.Work.Text
  alias Matara.Work.Views.WorkOrderHistoryEntry
  alias Matara.WorkProjections

  @runtime %Scope{kind: :runtime}

  setup do
    owner_user = AcceptanceFixtures.user(:owner)
    member_user = AcceptanceFixtures.user(:member)
    owner = Accounts.scope_for_user(owner_user)
    member = Accounts.scope_for_user(member_user)
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "History"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name ->
      {:ok, station} =
        ByID.create_station(owner, floor.default_revision_id, %{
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
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = runner(root, lead.id)

    {:ok, work_order} =
      Work.create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))

    projection = %{
      Projections.History.projection()
      | name: "work_order_history_#{System.unique_integer([:positive])}"
    }

    start_supervised!({Subscriber, {projection, callers: [self()]}})

    %{
      owner: owner,
      member: member,
      member_email: member_user.email,
      projection: projection,
      work_order_id: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: runner(child, packer.id)
    }
  end

  defp runner(work_item_id, station_id), do: worker_scope(work_item_id, station_id)

  defp settle(ctx) do
    for stream <- [ctx.work_order_id, ctx.root, ctx.child],
        {:ok, [_ | _] = events} <- [EventStore.read(stream)],
        do:
          true =
            EventStore.await_subscriber(ctx.projection, stream, length(events)) in [
              :ok,
              {:error, :event_not_found}
            ]

    :ok
  end

  defp history(scope, ctx, page \\ %{}) do
    settle(ctx)
    {:ok, page} = CrossContext.list_history(scope, ctx.work_order_id, page)
    page
  end

  defp kinds(page), do: Enum.map(page.data, &{to_string(&1.work_item_id), &1.kind})

  test "writes an entry for each event a user should see, oldest first", ctx do
    {:ok, _} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _} = Work.report_spend(ctx.packer, ctx.child, %{"amount_nano" => 5})
    {:ok, _} = Work.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
    {:ok, _} = Work.reject_work_item(ctx.supplier, ctx.child, %{"reason" => "Wrong box"})

    %{data: [submitted, created, committed, returned, rejected], next_after: nil} =
      history(ctx.member, ctx)

    assert %{
             kind: "submitted",
             actor: %{"kind" => "user", "name" => email},
             from_state: nil,
             to_state: "in_handoff",
             detail: %{"title" => "Delivery"},
             texts: %{"request" => "Prepare the delivery"}
           } = submitted

    assert email == ctx.member_email

    assert %{
             kind: "created",
             actor: %{"kind" => "station", "name" => "lead"},
             to_state: "in_handoff",
             detail: %{"title" => "Packing", "budget_nano" => 40},
             texts: %{"request" => "Pack it"}
           } = created

    assert to_string(created.work_item_id) == ctx.child

    assert %{
             kind: "committed",
             actor: %{"kind" => "station", "name" => "packer"},
             from_state: "in_handoff",
             to_state: "in_work",
             detail: %{"understanding_text_id" => understanding_id},
             texts: %{"understanding" => "OK"}
           } = committed

    assert %{from_state: "in_work", to_state: "in_review", texts: %{"result" => "Packed"}} =
             returned

    assert %{
             kind: "rejected",
             actor: %{"name" => "lead"},
             from_state: "in_review",
             to_state: "in_work",
             detail: %{"attempt" => 1},
             texts: %{"reason" => "Wrong box"}
           } = rejected

    assert submitted.seq < created.seq and created.seq < committed.seq
    assert understanding_id == Text.id(committed.work_order_id, "OK")
    refute "OK" in Map.values(committed.detail)
  end

  test "lists newest first, in pages, and only the kinds asked for", ctx do
    {:ok, _} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _} = Work.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})

    page = history(ctx.member, ctx, %{"order" => "desc", "limit" => "2"})
    assert [{_, "returned"}, {_, "committed"}] = kinds(page)

    {:ok, rest} =
      CrossContext.list_history(ctx.member, ctx.work_order_id, %{
        "order" => "desc",
        "before" => to_string(page.next_before)
      })

    assert [{_, "created"}, {_, "submitted"}] = kinds(rest)

    assert [{_, "submitted"}, {_, "returned"}] =
             kinds(history(ctx.member, ctx, %{"kind" => "submitted,returned"}))

    assert {:error, %Ecto.Changeset{errors: [kind: _]}} =
             CrossContext.list_history(ctx.member, ctx.work_order_id, %{"kind" => "nope"})
  end

  test "a runner sees the entries of its own Work Item only", ctx do
    {:ok, _} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

    assert [{child, "created"}, {child, "committed"}] = kinds(history(ctx.packer, ctx))
    assert child == ctx.child
    assert [{root, "submitted"}] = kinds(history(ctx.supplier, ctx))
    assert root == ctx.root

    assert {:error, {:forbidden, _}} = CrossContext.list_history(@runtime, ctx.work_order_id, %{})
    assert {:error, {:forbidden, _}} = CrossContext.subscribe_history(@runtime, ctx.work_order_id)
  end

  test "refuses a runner of another Work Order, and is not found for a missing one", ctx do
    stranger = stranger_scope(missing_work_item_id(), ctx.supplier.station_id)

    assert {:error, {:forbidden, message}} =
             CrossContext.list_history(stranger, ctx.work_order_id, %{})

    assert message ==
             "Only a user or the Worker of a Work Item of Work Order #{ctx.work_order_id} " <>
               "can read the History of it."

    assert {:error, {:forbidden, _}} = CrossContext.subscribe_history(stranger, ctx.work_order_id)

    assert {:error, :not_found} =
             CrossContext.list_history(ctx.member, missing_work_order_id(), %{})

    assert {:error, :not_found} =
             CrossContext.subscribe_history(ctx.member, missing_work_order_id())
  end

  test "writes the Blockers raised and cleared on a Work Item", ctx do
    projections =
      WorkProjections.start([
        Matara.Runtime.Subscribers.RaisedBlockers,
        Matara.Runtime.Subscribers.ClearedBlockers
      ])

    {:ok, _} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

    {:ok, _} =
      Runtime.report_actual(@runtime, ctx.child, %{
        "value" => "image_incompatible",
        "run" => 1,
        "reason" => "no arm64"
      })

    WorkProjections.settle(projections)
    {:ok, _} = Runtime.retry_runner(ctx.owner, ctx.child, %{"reason" => "Rebuilt the image"})

    assert [raised, cleared] =
             history(ctx.member, ctx, %{"kind" => "blocker_raised,blocker_cleared"}).data

    assert %{
             actor: %{"kind" => "station"},
             to_state: nil,
             detail: %{"reason" => "image_incompatible", "detail" => "no arm64"}
           } = raised

    assert %{
             actor: %{"kind" => "user"},
             detail: %{"blocker_id" => blocker_id},
             texts: %{"reason" => "Rebuilt the image"}
           } = cleared

    assert blocker_id == raised.detail["blocker_id"]
  end

  test "tells subscribers when the History changes", ctx do
    :ok = CrossContext.subscribe_history(ctx.member, ctx.work_order_id)
    {:ok, _} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    settle(ctx)

    work_order_id = ctx.work_order_id
    assert_receive {:work_order_history, ^work_order_id}
  end

  test "tells subscribers of the Work Orders when one changes", ctx do
    :ok = CrossContext.subscribe_orders()
    {:ok, _} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    settle(ctx)

    assert_receive :work_orders_changed
  end

  test "gives the last push back of the root Work Item with its reasons and round", ctx do
    assert Work.root_push_back(ctx.work_order_id) == nil

    {:ok, _} = Work.push_back_work_item(ctx.packer, ctx.child, %{"reasons" => "Which box?"})
    {:ok, _} = Work.push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "Which door?"})
    {:ok, _} = Work.amend_work_item(ctx.member, ctx.root, %{"reply" => "Front"})
    {:ok, _} = Work.push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "Which floor?"})
    settle(ctx)

    assert %{reasons: "Which floor?", round: 2} = Work.root_push_back(ctx.work_order_id)
  end

  test "another writer writes an entry in its own transaction", ctx do
    settle(ctx)
    {:ok, work_item_id} = Ids.parse_work_item_id(ctx.child)
    {:ok, work_order_id} = Ids.parse_work_order_id(ctx.work_order_id)

    attrs = %{
      work_order_id: work_order_id,
      work_item_id: work_item_id,
      kind: "paused",
      actor: :system,
      to_state: :paused,
      detail: %{note: "by hand"}
    }

    assert {:error, :rolled_back} =
             Repo.transact(fn ->
               History.write(attrs)
               {:error, :rolled_back}
             end)

    {:ok, entry} = Repo.transact(fn -> {:ok, History.write(attrs)} end)

    assert %WorkOrderHistoryEntry{from_state: "in_handoff", to_state: "paused"} = entry

    assert [{_, "submitted"}, {_, "created"}, {_, "paused"}] = kinds(history(ctx.member, ctx))
  end
end
