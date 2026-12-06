defmodule Matara.Work.Evented.CodecTest do
  use ExUnit.Case, async: true

  alias Matara.EventStore.{EventData, RecordedEvent}
  alias Matara.Work.Ids
  alias Matara.Work.Events.{WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}
  alias Matara.Work.Evented.Codec

  defp stored(%EventData{event_type: type, data: data}),
    do: %RecordedEvent{event_type: type, data: data |> Jason.encode!() |> Jason.decode!()}

  test "stores each event under its type and loads it back" do
    work_order_id = Ids.new_work_order_id()
    work_item_id = Ids.new_work_item_id()

    events = [
      {"work_order.created",
       %WorkOrderCreated{
         work_order_id: work_order_id,
         floor_id: Ecto.UUID.generate(),
         revision_id: Ecto.UUID.generate(),
         customer_id: nil,
         due_on: ~D[2026-12-31]
       }},
      {"work_order.submitted",
       %WorkOrderSubmitted{
         work_order_id: work_order_id,
         root_work_item_id: work_item_id,
         submitted_by_user_id: Ecto.UUID.generate()
       }},
      {"work_item.created",
       %WorkItemCreated{
         work_item_id: work_item_id,
         work_order_id: work_order_id,
         station_id: Ecto.UUID.generate(),
         title: "Delivery",
         request: "Prepare the delivery",
         budget_nano: 100
       }}
    ]

    for {type, event} <- events do
      assert %EventData{event_type: ^type} = data = Codec.encode(event)
      assert Codec.decode(stored(data)) == event
    end
  end

  test "stores ids as TypeID strings" do
    id = Ids.new_work_order_id()
    data = Codec.encode(%WorkOrderSubmitted{work_order_id: id}) |> stored()

    assert data.data["work_order_id"] == to_string(id)
    assert data.data["work_order_id"] =~ ~r/^#{Ids.work_order_prefix()}_/
  end
end
