defmodule Matara.Work.EventedTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, EventStore, Revisions}
  alias Matara.Revisions.Revision
  alias Matara.Work.Ids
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
end
