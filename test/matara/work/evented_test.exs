defmodule Matara.Work.EventedTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, EventStore, Revisions}
  alias Matara.Access.Scope
  alias Matara.Revisions.Revision
  alias Matara.Work.{Ids, Views}
  alias Matara.Work.Evented
  alias Matara.Work.Evented.Codec
  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}
  alias Matara.Work.WorkOrder

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.person(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Evented"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      Revisions.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    %{owner: owner, member: member, viewer: viewer, floor: floor, station: station, attrs: attrs}
  end

  defp stored_events(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))
    Enum.map(recorded, &Codec.decode/1)
  end

  test "submits a Work Order to its own stream", ctx do
    attrs = Map.merge(ctx.attrs, %{"customer_email" => ctx.member.user.email})

    assert {:ok, %WorkOrder{status: :submitted} = work_order} =
             Evented.submit_work_order(ctx.owner, attrs)

    assert TypeID.prefix(work_order.id) == Ids.work_order_prefix()
    assert TypeID.prefix(work_order.root_work_item_id) == Ids.work_item_prefix()
    assert work_order.revision_id == ctx.floor.default_revision_id
    assert work_order.customer_id == ctx.member.subject_id
    assert work_order.submitted_by_user_id == ctx.owner.subject_id
    assert %{station_id: station_id} = work_order.work_items[work_order.root_work_item_id]
    assert station_id == ctx.station.id

    assert [%WorkOrderCreated{}, %WorkOrderSubmitted{}, %WorkItemCreated{}] =
             events = stored_events(work_order)

    assert Enum.reduce(events, %WorkOrder{}, &WorkOrder.apply_event(&2, &1)) == work_order
    assert Repo.get!(Revision, ctx.floor.default_revision_id).frozen
  end

  test "lets members submit and refuses others", ctx do
    assert {:ok, %WorkOrder{}} = Evented.submit_work_order(ctx.member, ctx.attrs)
    assert {:error, :forbidden} = Evented.submit_work_order(ctx.viewer, ctx.attrs)
  end

  test "returns invalid input before freezing the Revision", ctx do
    assert {:error, %Ecto.Changeset{} = changeset} =
             Evented.submit_work_order(ctx.member, Map.delete(ctx.attrs, "title"))

    assert %{title: ["can't be blank"]} = errors_on(changeset)
    refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
  end

  test "refuses a customer who is not a visible person", ctx do
    attrs = Map.put(ctx.attrs, "customer_id", Ecto.UUID.generate())

    assert {:error, changeset} = Evented.submit_work_order(ctx.member, attrs)
    assert %{customer_id: ["must identify a visible person"]} = errors_on(changeset)
  end

  test "keeps the Revision unfrozen when a Profile is not available", ctx do
    attrs = Map.put(ctx.attrs, "profile", "missing")

    assert {:error, {:rule, "profile must name an available Profile" <> _}} =
             Evented.submit_work_order(ctx.member, attrs)

    refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
  end

  describe "get_work_order/2" do
    test "reads the submitted Work Order and its root Work Item back from the views", ctx do
      attrs =
        Map.merge(ctx.attrs, %{
          "customer_email" => ctx.member.user.email,
          "due_on" => "2026-12-31",
          "acceptance" => "Delivered"
        })

      {:ok, submitted} = Evented.submit_work_order(ctx.member, attrs)
      id = submitted.id
      root_id = submitted.root_work_item_id
      floor_id = ctx.floor.id
      revision_id = ctx.floor.default_revision_id
      customer_id = ctx.member.subject_id
      station_id = ctx.station.id

      assert {:ok,
              %Views.WorkOrder{
                id: ^id,
                floor_id: ^floor_id,
                revision_id: ^revision_id,
                customer_id: ^customer_id,
                due_on: ~D[2026-12-31],
                status: "submitted",
                submitted_by_user_id: submitted_by,
                root_work_item_id: ^root_id,
                root_work_item: %Views.WorkItem{
                  id: ^root_id,
                  work_order_id: ^id,
                  station_id: ^station_id,
                  title: "Delivery",
                  request: "Prepare the delivery",
                  acceptance: "Delivered",
                  budget_nano: 100
                }
              }} = Evented.get_work_order(ctx.owner, to_string(id))

      assert submitted_by == ctx.member.subject_id
      assert {:ok, %Views.WorkOrder{id: ^id}} = Evented.get_work_order(ctx.viewer, id)
    end

    test "lets a runner see the Work Order of its own Work Item only", ctx do
      {:ok, submitted} = Evented.submit_work_order(ctx.member, ctx.attrs)
      {:ok, other} = Evented.submit_work_order(ctx.member, ctx.attrs)
      runner = runner(submitted.root_work_item_id)

      assert {:ok, %Views.WorkOrder{}} = Evented.get_work_order(runner, submitted.id)
      assert {:error, :not_found} = Evented.get_work_order(runner, other.id)
    end

    test "shows the runtime nothing", ctx do
      {:ok, submitted} = Evented.submit_work_order(ctx.member, ctx.attrs)

      assert {:error, :not_found} =
               Evented.get_work_order(%Scope{kind: :runtime}, submitted.id)
    end

    test "is not found for an id that is not a visible Work Order", ctx do
      {:ok, submitted} = Evented.submit_work_order(ctx.member, ctx.attrs)

      for id <- [
            Ids.new_work_order_id(),
            submitted.root_work_item_id,
            Ecto.UUID.generate(),
            "x",
            nil
          ] do
        assert {:error, :not_found} = Evented.get_work_order(ctx.owner, id)
      end
    end
  end

  describe "list_work_orders/2" do
    setup ctx do
      {:ok, other_floor} = CrossContext.create_floor(ctx.owner, %{"name" => "Other"})
      {:ok, one} = Evented.submit_work_order(ctx.member, ctx.attrs)
      {:ok, two} = Evented.submit_work_order(ctx.member, ctx.attrs)
      [first, second] = Enum.sort_by([one, two], &TypeID.uuid_bytes(&1.id))
      %{first: first, second: second, other_floor: other_floor}
    end

    defp ids(%{data: data}), do: Enum.map(data, & &1.id)

    test "lists Work Orders with their root Work Item in id order", ctx do
      assert {:ok, %{data: [first, second], next_after: nil}} =
               Evented.list_work_orders(ctx.owner, %{"floor_id" => ctx.floor.id})

      assert first.id == ctx.first.id
      assert %Views.WorkItem{title: "Delivery"} = first.root_work_item
      assert second.id == ctx.second.id

      assert {:ok, page} =
               Evented.list_work_orders(ctx.viewer, %{
                 "floor_id" => ctx.floor.id,
                 "order" => "desc"
               })

      assert ids(page) == [ctx.second.id, ctx.first.id]
    end

    test "filters by floor", ctx do
      assert {:ok, %{data: []}} =
               Evented.list_work_orders(ctx.owner, %{"floor_id" => ctx.other_floor.id})
    end

    test "pages after a cursor", ctx do
      assert {:ok, %{data: [_], next_after: cursor} = page} =
               Evented.list_work_orders(ctx.owner, %{"floor_id" => ctx.floor.id, "limit" => 1})

      assert ids(page) == [ctx.first.id]
      assert cursor == to_string(ctx.first.id)

      assert {:ok, page} =
               Evented.list_work_orders(ctx.owner, %{
                 "floor_id" => ctx.floor.id,
                 "limit" => 1,
                 "after" => cursor
               })

      assert ids(page) == [ctx.second.id]

      assert {:error, %Ecto.Changeset{}} =
               Evented.list_work_orders(ctx.owner, %{"after" => Ecto.UUID.generate()})
    end

    test "lists for a runner only the Work Order its Work Item is the root of", ctx do
      runner = runner(ctx.first.root_work_item_id)
      assert {:ok, page} = Evented.list_work_orders(runner, %{})
      assert ids(page) == [ctx.first.id]

      assert {:ok, %{data: []}} = Evented.list_work_orders(%Scope{kind: :runtime}, %{})
    end
  end

  defp runner(work_item_id),
    do: %Scope{kind: :runner, subject_id: to_string(work_item_id)}
end
