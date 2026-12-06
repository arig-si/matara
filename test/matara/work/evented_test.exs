defmodule Matara.Work.EventedTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, EventStore, Revisions}
  alias Matara.Work.Events.{Codec, WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}
  alias Matara.Work.{Evented, WorkOrder}

  @attrs %{"title" => "Delivery", "request" => "Prepare the delivery", "budget_nano" => 100}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Evented"})
    revision_id = floor.default_revision_id
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, revision_id, %{})

    {:ok, station} =
      Revisions.create_station(owner, revision_id, %{"group_id" => group.id, "name" => "lead"})

    %{owner: owner, member: member, floor: floor, revision_id: revision_id, station: station}
  end

  defp attrs(floor, extra \\ %{}), do: @attrs |> Map.put("floor_id", floor.id) |> Map.merge(extra)

  defp events(stream_name) do
    {:ok, recorded} = EventStore.read(stream_name)
    recorded
  end

  test "appends the submit's events to the Work Order's stream", context do
    %{member: member, floor: floor, revision_id: revision_id, station: station} = context

    assert {:ok, %WorkOrder{id: "wo_" <> _ = id, root_work_item_id: "wi_" <> _ = root_id}} =
             Evented.submit_work_order(member, attrs(floor))

    recorded = events(id)
    assert Enum.map(recorded, &{&1.stream_name, &1.event_number}) == [{id, 1}, {id, 2}, {id, 3}]

    member_id = member.subject_id
    floor_id = floor.id
    station_id = station.id

    assert [
             %WorkOrderCreated{
               work_order_id: ^id,
               floor_id: ^floor_id,
               revision_id: ^revision_id
             },
             %WorkOrderSubmitted{submitted_by_user_id: ^member_id, root_work_item_id: ^root_id},
             %WorkItemCreated{work_item_id: ^root_id, station_id: ^station_id, parent_id: nil}
           ] = Enum.map(recorded, &Codec.decode/1)

    assert {:ok, %{frozen: true}} = Revisions.get_revision(member, revision_id)
  end

  test "gives each Work Order its own stream", %{member: member, floor: floor} do
    assert {:ok, %{id: first}} = Evented.submit_work_order(member, attrs(floor))
    assert {:ok, %{id: second}} = Evented.submit_work_order(member, attrs(floor))

    assert first != second
    assert length(events(first)) == 3
    assert length(events(second)) == 3
  end

  test "makes the person named by customer_email the customer", context do
    %{owner: owner, member: member, floor: floor} = context
    customer = AcceptanceFixtures.person(:member)

    assert {:ok, %{customer_id: customer_id}} =
             Evented.submit_work_order(owner, attrs(floor, %{"customer_email" => customer.email}))

    assert customer_id == customer.id

    assert {:error, %Ecto.Changeset{}} =
             Evented.submit_work_order(
               member,
               attrs(floor, %{"customer_email" => customer.email, "customer_id" => customer.id})
             )
  end

  test "selects the Station's profile or refuses an unknown one", %{member: member, floor: floor} do
    assert {:ok, %{work_items: items}} = Evented.submit_work_order(member, attrs(floor))
    assert [%{profile: nil}] = Map.values(items)

    assert {:error, {:rule, "profile must name an available Profile" <> _}} =
             Evented.submit_work_order(member, attrs(floor, %{"profile" => "missing"}))
  end

  test "rolls back the freeze when the submit is refused", context do
    %{member: member, floor: floor, revision_id: revision_id} = context

    assert {:error, %Ecto.Changeset{}} =
             Evented.submit_work_order(member, attrs(floor, %{"budget_nano" => 0}))

    assert {:ok, %{frozen: false}} = Revisions.get_revision(member, revision_id)
  end

  test "refuses a scope that is not a member", %{floor: floor} do
    runtime = %Matara.Access.Scope{kind: :system}
    assert {:error, :forbidden} = Evented.submit_work_order(runtime, attrs(floor))
  end
end
