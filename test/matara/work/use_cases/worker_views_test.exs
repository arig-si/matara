defmodule Matara.Work.UseCases.WorkerViewsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Work
  alias Matara.Work.Projections

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Worker views"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn attrs ->
      {:ok, station} =
        ByID.create_station(
          owner,
          floor.default_revision_id,
          Map.put(attrs, "group_id", group.id)
        )

      station
    end

    lead = station.(%{"name" => "lead"})
    packer = station.(%{"name" => "packer"})

    {:ok, submitted, _version} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "acceptance" => "It is delivered",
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

    [child] = work_order.work_items[submitted.root_work_item_id].child_ids
    child = to_string(child)

    projection = %{
      Projections.Inbox.projection()
      | name: "work_item_inbox_#{System.unique_integer([:positive])}"
    }

    start_supervised!(EventStore.subscriber_spec(projection, callers: [self()]))

    %{
      owner: owner,
      member: member,
      floor: floor,
      lead: lead,
      packer: packer,
      projection: projection,
      stream: to_string(submitted.id),
      work_order_id: submitted.id,
      root: root,
      child: child,
      supplier: supplier,
      packer_worker: worker_scope(child)
    }
  end

  defp settle(ctx) do
    {:ok, events} = EventStore.read(ctx.stream)
    :ok = EventStore.await_subscriber(ctx.projection, ctx.stream, length(events))
  end

  describe "fetch_worker_view/2" do
    test "gives a root Work Item's worker its view, naming the Work Order's customer", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.packer_worker, ctx.child, %{"understanding" => "Ok"})

      {:ok, _, _version} = report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 7})

      settle(ctx)

      assert {:ok, view} = Work.fetch_worker_view(ctx.supplier, ctx.root)

      assert %{
               title: "Delivery",
               request: "Prepare the delivery",
               acceptance: "It is delivered",
               commitment: nil,
               result: nil,
               state: "in_handoff",
               attempt: 1,
               push_back_round: 0,
               budget_nano: 100,
               spent_nano: 7,
               attachments: [],
               unread: 1,
               kind: "work_order",
               customer_id: nil,
               customer_station_name: nil
             } = view

      assert to_string(view.work_item_id) == ctx.root
      assert view.work_order_id == ctx.work_order_id
      assert view.submitted_by == %{kind: "user", id: ctx.member.subject_id}
      assert view.station.name == "lead"
      assert is_integer(view.handoff_rounds)
      assert [%{name: "packer"} = station] = view.stations
      refute Map.has_key?(station, :load)
    end

    test "names the customer Station of a child Work Item", ctx do
      assert {:ok, view} = Work.fetch_worker_view(ctx.packer_worker, ctx.child)

      assert %{
               title: "Packing",
               kind: "work_item",
               customer_id: nil,
               submitted_by: nil,
               customer_station_name: "lead",
               budget_nano: 40
             } = view

      assert view.station.name == "packer"
    end

    test "is only for the worker of the Work Item", ctx do
      assert {:error, {:forbidden, _}} = Work.fetch_worker_view(ctx.member, ctx.root)

      assert {:error, :not_found} = Work.fetch_worker_view(ctx.packer_worker, ctx.root)

      assert {:error, :not_found} =
               Work.fetch_worker_view(ctx.packer_worker, missing_work_item_id())

      assert {:error, :not_found} = Work.fetch_worker_view(stranger_scope(ctx.root), ctx.root)
    end
  end

  describe "fetch_worker_wake/2" do
    test "gives the state, the unread count and whether it ended, and tells of changes", ctx do
      settle(ctx)
      :ok = Work.subscribe_inbox(ctx.supplier, ctx.root)

      assert {:ok, %{state: "in_handoff", unread: 0, ended: false}} =
               Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} =
        commit_work_item(ctx.packer_worker, ctx.child, %{"understanding" => "Ok"})

      settle(ctx)
      assert_receive {:work_item_inbox, _}
      assert {:ok, %{unread: 1}} = Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} =
        commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Ok"})

      settle(ctx)
      assert_receive {:work_item_inbox, _}
      assert {:ok, %{state: "in_work"}} = Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} = cancel_work_item(ctx.member, ctx.root, %{"reason" => "Late"})
      settle(ctx)
      assert_receive {:work_item_inbox, _}

      assert {:ok, %{state: "cancelled", ended: true}} =
               Work.fetch_worker_wake(ctx.supplier, ctx.root)
    end

    test "tells open children from those that wait for the worker", ctx do
      settle(ctx)

      assert {:ok, %{waits_for: 1, waiting_children: []}} =
               Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} =
        push_back_work_item(ctx.packer_worker, ctx.child, %{"reasons" => "Which boxes?"})

      assert {:ok,
              %{
                waits_for: 0,
                waiting_children: [%{work_item_id: child, title: "Packing", state: "pushed_back"}]
              }} = Work.fetch_worker_wake(ctx.supplier, ctx.root)

      assert to_string(child) == ctx.child

      {:ok, _, _version} = amend_work_item(ctx.supplier, ctx.child, %{"reply" => "Any."})

      {:ok, _, _version} =
        commit_work_item(ctx.packer_worker, ctx.child, %{"understanding" => "Ok"})

      assert {:ok, %{waits_for: 1, waiting_children: []}} =
               Work.fetch_worker_wake(ctx.supplier, ctx.root)

      {:ok, _, _version} =
        return_work_item(ctx.packer_worker, ctx.child, %{"result" => "Packed."})

      assert {:ok, %{waits_for: 0, waiting_children: [%{state: "in_review"}]}} =
               Work.fetch_worker_wake(ctx.supplier, ctx.root)
    end

    test "counts the worker's open Asks that wait", ctx do
      settle(ctx)

      {:ok, _ask} = post_ask(ctx.packer_worker, ctx.child, %{"text" => "Blue or red?"})
      assert {:ok, %{waits_for: 0}} = Work.fetch_worker_wake(ctx.packer_worker, ctx.child)

      {:ok, ask} =
        post_ask(ctx.packer_worker, ctx.child, %{"text" => "Which boxes?", "wait" => true})

      assert {:ok, %{waits_for: 1}} = Work.fetch_worker_wake(ctx.packer_worker, ctx.child)

      {:ok, _ask} = post_answer(ctx.supplier, to_string(ask.id), %{"answer" => "Any."})
      assert {:ok, %{waits_for: 0}} = Work.fetch_worker_wake(ctx.packer_worker, ctx.child)
    end

    test "is only for the worker of the Work Item", ctx do
      assert {:error, {:forbidden, _}} = Work.fetch_worker_wake(ctx.member, ctx.root)

      assert {:error, :not_found} = Work.fetch_worker_wake(ctx.packer_worker, ctx.root)

      assert {:error, :not_found} =
               Work.fetch_worker_wake(ctx.packer_worker, missing_work_item_id())
    end
  end
end
