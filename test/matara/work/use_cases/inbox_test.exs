defmodule Matara.Work.UseCases.InboxTest do
  use Matara.DataCase, async: true

  import Ecto.Query

  alias EventSourcing.Subscription
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Revisions
  alias Matara.Revisions.Station
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Views

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Inbox"})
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
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = submitted.root_work_item_id
    supplier = worker_scope(root)

    {:ok, work_order, _version} =
      create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    [child] = work_order.work_items[root].child_ids

    projection = %{
      Projections.Inbox.projection()
      | name: "work_item_inbox_#{System.unique_integer([:positive])}"
    }

    start_supervised!(EventStore.subscriber_spec(projection, callers: [self()]))

    %{
      member: member,
      projection: projection,
      stream: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: worker_scope(child)
    }
  end

  defp settle(ctx) do
    {:ok, events} = EventStore.read(ctx.stream)
    :ok = EventStore.await_subscriber(ctx.projection, ctx.stream, length(events))
    length(events)
  end

  defp actors(scope, id) do
    {:ok, %{entries: entries, actor_names: names}} = Work.list_unread_entries(scope, id)
    Enum.map(entries, &names[&1.actor])
  end

  test "writes the entries of a Work Item's inbox as the projection reaches them", ctx do
    {:ok, _, _version} = commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _, _version} = return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})

    {:ok, _, _version} =
      reject_work_item(ctx.supplier, ctx.child, %{"reason" => "Wrong box"})

    settle(ctx)

    assert {:ok, %{entries: [committed, returned], pending: 0}} =
             Work.list_unread_entries(ctx.supplier, ctx.root)

    assert committed.position < returned.position

    child = to_string(ctx.child)

    assert %{
             kind: :committed,
             detail: %{"work_item_id" => ^child},
             understanding_text: %{body: "OK"}
           } = committed

    assert %{kind: :returned, detail: %{"work_item_id" => ^child}} = returned

    assert {:ok, %{entries: [%{kind: :rejected, reason_text: %{body: "Wrong box"}}]}} =
             Work.list_unread_entries(ctx.packer, ctx.child)

    assert actors(ctx.packer, ctx.child) == ["lead"]
  end

  test "names the actors of an unread entry as they are called when it is read", ctx do
    {:ok, _, _version} = commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    settle(ctx)

    Repo.update_all(where(Station, name: "packer"), set: [name: "wrapper"])
    assert ["wrapper"] = actors(ctx.supplier, ctx.root)

    Repo.update_all(Views.WorkItemInboxEntry, set: [actor_id: Ecto.UUID.generate()])
    assert [nil] = actors(ctx.supplier, ctx.root)

    Repo.update_all(Views.WorkItemInboxEntry, set: [actor_kind: :user])
    assert [nil] = actors(ctx.supplier, ctx.root)
  end

  test "rebuilds the inbox from the events and keeps what was read", ctx do
    {:ok, _, _version} = commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _, _version} = return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
    settle(ctx)

    {:ok, %{entries: [first, second]}} = Work.list_unread_entries(ctx.supplier, ctx.root)
    {:ok, _} = Work.mark_entries_read(ctx.supplier, ctx.root, first.position)

    :ok = stop_supervised!({EventStore, ctx.projection.partition, ctx.projection.name})
    Repo.delete_all(Views.WorkItemInboxEntry)
    Repo.update_all(where(Subscription, name: ^ctx.projection.name), set: [last_seen: 0])
    start_supervised!(EventStore.subscriber_spec(ctx.projection, callers: [self()]))
    settle(ctx)

    assert {:ok, %{entries: [^second], pending: 0}} =
             Work.list_unread_entries(ctx.supplier, ctx.root)
  end

  test "marks entries read up to a position, never back and never past the newest", ctx do
    {:ok, _, _version} = commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _, _version} = return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
    settle(ctx)

    {:ok, %{entries: [first, second]}} = Work.list_unread_entries(ctx.supplier, ctx.root)

    assert {:ok, first.position} ==
             Work.mark_entries_read(ctx.supplier, ctx.root, first.position)

    assert {:ok, %{entries: [^second], pending: 0}} =
             Work.list_unread_entries(ctx.supplier, ctx.root)

    assert {:ok, first.position} == Work.mark_entries_read(ctx.supplier, ctx.root, 0)

    assert {:ok, second.position} ==
             Work.mark_entries_read(ctx.supplier, ctx.root, second.position + 1_000)

    {:ok, _, _version} =
      reject_work_item(ctx.supplier, ctx.child, %{"reason" => "Wrong box"})

    {:ok, _, _version} =
      return_work_item(ctx.packer, ctx.child, %{"result" => "Packed again"})

    settle(ctx)

    assert {:ok, %{entries: [entry]}} = Work.list_unread_entries(ctx.supplier, ctx.root)
    assert entry.result_text.body == "Packed again"

    assert {:error, %Ecto.Changeset{}} =
             Work.mark_entries_read(ctx.supplier, ctx.root, "everything")
  end

  test "reads and marks without touching the Work Order's stream", ctx do
    {:ok, _, _version} = commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    version = settle(ctx)

    {:ok, %{entries: [entry]}} = Work.list_unread_entries(ctx.supplier, ctx.root)
    {:ok, _} = Work.mark_entries_read(ctx.supplier, ctx.root, entry.position)

    {:ok, events} = EventStore.read(ctx.stream)
    assert length(events) == version
  end

  test "lets only the supplier of a Work Item read and mark its inbox", ctx do
    settle(ctx)

    for scope <- [ctx.member, ctx.packer] do
      assert {:error, {:forbidden, _}} = Work.list_unread_entries(scope, ctx.root)
      assert {:error, {:forbidden, _}} = Work.mark_entries_read(scope, ctx.root, 1)
    end

    assert {:ok, %{entries: [], pending: 0}} =
             Work.list_unread_entries(ctx.supplier, ctx.root)
  end

  test "reading the inbox marks what was read", ctx do
    {:ok, _, _version} = commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    settle(ctx)

    assert {:ok, %{entries: [%{kind: :committed}]}} = Work.read_inbox(ctx.supplier, ctx.root)
    assert {:ok, %{entries: []}} = Work.read_inbox(ctx.supplier, ctx.root)
  end
end
