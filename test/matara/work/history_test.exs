defmodule Matara.Work.HistoryTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.History
  alias Matara.Work.Projections
  alias Matara.Work.Text
  alias Matara.Work.Views.WorkOrderHistoryEntry
  alias Matara.WorkSubscribers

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

    Enum.each(["lead", "packer"], station)

    {:ok, submitted, _version} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = runner(root)

    {:ok, work_order, _version} =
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

    start_supervised!(EventStore.subscriber_spec(projection, callers: [self()]))

    %{
      owner: owner,
      member: member,
      member_email: member_user.email,
      projection: projection,
      work_order_id: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: runner(child)
    }
  end

  defp runner(work_item_id), do: worker_scope(work_item_id)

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

  test "gives the whole History of a Work Order as a list, oldest first", ctx do
    {:ok, _, _version} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _, _version} = Work.report_spend(ctx.packer, ctx.child, %{"amount_nano" => 5})

    %{data: entries} = history(ctx.member, ctx)

    assert {:ok, ^entries} = CrossContext.get_work_order_history(ctx.member, ctx.work_order_id)
  end

  test "writes an entry for each event a user should see, oldest first", ctx do
    {:ok, _, _version} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _, _version} = Work.report_spend(ctx.packer, ctx.child, %{"amount_nano" => 5})
    {:ok, _, _version} = Work.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})

    {:ok, _, _version} =
      Work.reject_work_item(ctx.supplier, ctx.child, %{"reason" => "Wrong box"})

    %{data: [submitted, created, committed, returned, rejected], next_after: nil} =
      history(ctx.member, ctx)

    assert %{
             kind: "submitted",
             actor: %{"kind" => "user", "name" => email},
             from_state: nil,
             to_state: "in_handoff",
             detail: %{"title" => "Delivery"},
             request_text: %{body: "Prepare the delivery"}
           } = submitted

    assert email == ctx.member_email

    assert %{
             kind: "created",
             actor: %{"kind" => "station", "name" => "lead"},
             to_state: "in_handoff",
             detail: %{"title" => "Packing", "budget_nano" => 40},
             request_text: %{body: "Pack it"}
           } = created

    assert to_string(created.work_item_id) == ctx.child

    assert %{
             kind: "committed",
             actor: %{"kind" => "station", "name" => "packer"},
             from_state: "in_handoff",
             to_state: "in_work",
             understanding_text_id: understanding_id,
             understanding_text: %{body: "OK"}
           } = committed

    assert %{from_state: "in_work", to_state: "in_review", result_text: %{body: "Packed"}} =
             returned

    assert %{
             kind: "rejected",
             actor: %{"name" => "lead"},
             from_state: "in_review",
             to_state: "in_work",
             detail: %{"attempt" => 1},
             reason_text: %{body: "Wrong box"}
           } = rejected

    assert submitted.seq < created.seq and created.seq < committed.seq
    assert understanding_id == Text.id(committed.work_order_id, "OK")
    refute Map.has_key?(committed.detail, "understanding_text_id")
  end

  test "names each actor as it is when the History is read", ctx do
    {:ok, _, _version} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    settle(ctx)
    {:ok, work_item_id} = Ids.parse_work_item_id(ctx.child)
    work_item = Repo.get!(Work.Views.WorkItem, work_item_id)
    station = Repo.get!(Matara.Revisions.Station, work_item.station_id)
    station |> Ecto.Changeset.change(name: "shipper") |> Repo.update!()

    assert [%{actor: %{"name" => "shipper"}}] =
             history(ctx.member, ctx, %{"kind" => "committed"}).data

    for {kind, name} <- [{"station", "station"}, {"user", "user"}] do
      entry =
        Repo.get_by!(WorkOrderHistoryEntry,
          kind: "committed",
          work_order_id: work_item.work_order_id
        )

      actor = %{"kind" => kind, "id" => Ecto.UUID.generate()}
      entry |> Ecto.Changeset.change(actor: actor) |> Repo.update!()

      expected = "[a deleted #{name}]"

      assert [%{actor: %{"name" => ^expected}}] =
               history(ctx.member, ctx, %{"kind" => "committed"}).data
    end
  end

  test "lists newest first, in pages, and only the kinds asked for", ctx do
    {:ok, _, _version} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _, _version} = Work.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})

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

  test "refuses a runner, and is not found for a missing one", ctx do
    stranger = stranger_scope(missing_work_item_id())

    assert {:error, {:forbidden, message}} =
             CrossContext.list_history(stranger, ctx.work_order_id, %{})

    assert message == "Only a user can read the History of Work Order #{ctx.work_order_id}."

    assert {:error, {:forbidden, _}} = CrossContext.subscribe_history(stranger, ctx.work_order_id)
    assert :ok = CrossContext.subscribe_history(ctx.packer, ctx.work_order_id)

    assert {:error, :not_found} =
             CrossContext.list_history(ctx.member, missing_work_order_id(), %{})

    assert {:error, :not_found} =
             CrossContext.subscribe_history(ctx.member, missing_work_order_id())
  end

  test "writes the Blockers raised and cleared on a Work Item", ctx do
    handlers =
      WorkSubscribers.start([
        Matara.Runtime.EventHandlers.RaisedBlockers.event_handler(),
        Matara.Runtime.EventHandlers.ClearedBlockers.event_handler()
      ])

    {:ok, _, _version} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

    {:ok, _} =
      Runtime.report_state(Scope.system(), ctx.child, %{
        "value" => "image_incompatible",
        "run" => 1,
        "reason" => "no arm64"
      })

    WorkSubscribers.settle(handlers)

    {:ok, _, _version} =
      Runtime.retry_runner(ctx.owner, ctx.child, %{"reason" => "Rebuilt the image"})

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
             reason_text: %{body: "Rebuilt the image"}
           } = cleared

    assert blocker_id == raised.detail["blocker_id"]
  end

  test "tells subscribers when the History changes", ctx do
    :ok = CrossContext.subscribe_history(ctx.member, ctx.work_order_id)
    {:ok, _, _version} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    settle(ctx)

    work_order_id = ctx.work_order_id
    assert_receive {:work_order_history, ^work_order_id}
  end

  test "tells subscribers of the Work Orders when one changes", ctx do
    :ok = CrossContext.subscribe_orders()
    {:ok, _, _version} = Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    settle(ctx)

    assert_receive :work_orders_changed
  end

  test "gives the last push back of the root Work Item with its reasons and round", ctx do
    assert Work.root_push_back(ctx.work_order_id) == nil

    {:ok, _, _version} =
      Work.push_back_work_item(ctx.packer, ctx.child, %{"reasons" => "Which box?"})

    {:ok, _, _version} =
      Work.push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "Which door?"})

    {:ok, _, _version} = Work.amend_work_item(ctx.member, ctx.root, %{"reply" => "Front"})

    {:ok, _, _version} =
      Work.push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "Which floor?"})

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
