defmodule Matara.Work.Evented.InboxProjectionTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, EventStore, Revisions}
  alias Matara.Access.Scope
  alias Matara.EventStore.Projection
  alias Matara.Work.Evented
  alias Matara.Work.Evented.InboxProjection

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Inbox"})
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
      Evented.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Prepare the delivery",
        "budget_nano" => 100
      })

    root = submitted.root_work_item_id
    supplier = %{runner(root) | station_id: lead.id}

    {:ok, work_order} =
      Evented.create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    [child] = work_order.work_items[root].child_ids

    projection = %{
      InboxProjection.projection()
      | name: "work_item_inbox_#{System.unique_integer([:positive])}"
    }

    start_supervised!({Projection, {projection, callers: [self()]}})

    %{
      member: member,
      projection: projection,
      stream: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: %{runner(child) | station_id: packer.id}
    }
  end

  defp runner(work_item_id), do: %Scope{kind: :runner, subject_id: to_string(work_item_id)}

  defp settle(ctx) do
    {:ok, events} = EventStore.read(ctx.stream)
    :ok = EventStore.await_projection(ctx.projection, ctx.stream, length(events))
    length(events)
  end

  defp texts(scope, id) do
    {:ok, %{entries: entries}} = Evented.list_unread_entries(scope, id)
    Enum.map(entries, & &1.text)
  end

  test "writes the entries of a Work Item's inbox as the projection reaches them", ctx do
    {:ok, _} = Evented.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _} = Evented.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
    {:ok, _} = Evented.reject_work_item(ctx.supplier, ctx.child, %{"reason" => "Wrong box"})
    settle(ctx)

    assert {:ok, %{entries: [committed, returned], pending: 0}} =
             Evented.list_unread_entries(ctx.supplier, ctx.root)

    assert committed.position < returned.position

    assert committed.text ==
             "packer committed to Work Item #{ctx.child}. Its understanding:\nOK\nNothing needs acknowledging."

    assert returned.text =~ "Result returned by packer for Work Item #{ctx.child}."

    assert texts(ctx.packer, ctx.child) == [
             "Your result was rejected by lead. Reason:\nWrong box"
           ]
  end

  test "marks entries read up to a position, never back and never past the newest", ctx do
    {:ok, _} = Evented.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _} = Evented.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
    settle(ctx)

    {:ok, %{entries: [first, second]}} = Evented.list_unread_entries(ctx.supplier, ctx.root)

    assert {:ok, first.position} ==
             Evented.mark_entries_read(ctx.supplier, ctx.root, first.position)

    assert {:ok, %{entries: [^second], pending: 0}} =
             Evented.list_unread_entries(ctx.supplier, ctx.root)

    assert {:ok, first.position} == Evented.mark_entries_read(ctx.supplier, ctx.root, 0)

    assert {:ok, second.position} ==
             Evented.mark_entries_read(ctx.supplier, ctx.root, second.position + 1_000)

    {:ok, _} = Evented.reject_work_item(ctx.supplier, ctx.child, %{"reason" => "Wrong box"})
    {:ok, _} = Evented.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed again"})
    settle(ctx)

    assert [text] = texts(ctx.supplier, ctx.root)
    assert text =~ "Packed again"

    assert {:error, %Ecto.Changeset{}} =
             Evented.mark_entries_read(ctx.supplier, ctx.root, "everything")
  end

  test "reads and marks without touching the Work Order's stream", ctx do
    {:ok, _} = Evented.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    version = settle(ctx)

    {:ok, %{entries: [entry]}} = Evented.list_unread_entries(ctx.supplier, ctx.root)
    {:ok, _} = Evented.mark_entries_read(ctx.supplier, ctx.root, entry.position)

    {:ok, events} = EventStore.read(ctx.stream)
    assert length(events) == version
  end

  test "lets only the supplier of a Work Item read, mark and follow its inbox", ctx do
    settle(ctx)

    for scope <- [ctx.member, ctx.packer] do
      assert {:error, {:forbidden, _}} = Evented.list_unread_entries(scope, ctx.root)
      assert {:error, {:forbidden, _}} = Evented.mark_entries_read(scope, ctx.root, 1)
      assert {:error, {:forbidden, _}} = Evented.subscribe_inbox(scope, ctx.root)
    end

    assert {:ok, %{entries: [], pending: 0}} =
             Evented.list_unread_entries(ctx.supplier, ctx.root)
  end

  test "tells a subscriber about the new entries and states of its Work Item only", ctx do
    settle(ctx)
    :ok = Evented.subscribe_inbox(ctx.supplier, ctx.root)
    {root, child} = {to_string(ctx.root), to_string(ctx.child)}

    {:ok, _} = Evented.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})
    {:ok, _} = Evented.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "OK"})
    settle(ctx)

    assert_received {:work_item_inbox, ^root, {:entry, %{position: position, text: text}}}

    assert {:ok, %{entries: [%{position: ^position, text: ^text}]}} =
             Evented.list_unread_entries(ctx.supplier, ctx.root)

    assert_received {:work_item_inbox, ^root, {:state, :in_work}}
    refute_received {:work_item_inbox, ^child, _message}
    refute_received {:work_item_inbox, ^root, _message}

    :ok = Evented.unsubscribe_inbox(ctx.root)
    {:ok, _} = Evented.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
    settle(ctx)

    refute_received {:work_item_inbox, _id, _message}
  end
end
