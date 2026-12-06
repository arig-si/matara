defmodule Matara.Work.Events.CodecTest do
  use ExUnit.Case, async: true

  alias Matara.EventStore.{EventData, RecordedEvent}
  alias Matara.Work.Events.{Codec, WorkItemCreated, WorkOrderCreated, WorkOrderSubmitted}

  defp stored(%EventData{event_type: type, data: data}),
    do: %RecordedEvent{event_type: type, data: data |> Jason.encode!() |> Jason.decode!()}

  test "an event survives being stored as JSON" do
    for event <- [
          %WorkOrderCreated{
            work_order_id: "wo_01jebk3m6sfx8b6s3w2yq7x0zt",
            floor_id: "0193b6a0-0000-7000-8000-000000000001",
            revision_id: "0193b6a0-0000-7000-8000-000000000002",
            customer_id: nil,
            due_on: ~D[2026-12-31]
          },
          %WorkOrderCreated{
            work_order_id: "wo_01jebk3m6sfx8b6s3w2yq7x0zt",
            floor_id: "0193b6a0-0000-7000-8000-000000000001",
            revision_id: "0193b6a0-0000-7000-8000-000000000002"
          },
          %WorkOrderSubmitted{
            work_order_id: "wo_01jebk3m6sfx8b6s3w2yq7x0zt",
            submitted_by_user_id: "0193b6a0-0000-7000-8000-000000000004",
            root_work_item_id: "wi_01jebk3m6sfx8b6s3w2yq7x0zv"
          },
          %WorkItemCreated{
            work_order_id: "wo_01jebk3m6sfx8b6s3w2yq7x0zt",
            work_item_id: "wi_01jebk3m6sfx8b6s3w2yq7x0zv",
            station_id: "0193b6a0-0000-7000-8000-000000000003",
            title: "Delivery",
            request: "Prepare the delivery",
            budget_nano: 100
          }
        ] do
      assert event |> Codec.encode() |> stored() |> Codec.decode() == event
    end
  end

  test "names each event type" do
    assert %EventData{event_type: "work_order.submitted"} =
             Codec.encode(%WorkOrderSubmitted{
               work_order_id: "wo_01jebk3m6sfx8b6s3w2yq7x0zt",
               submitted_by_user_id: "0193b6a0-0000-7000-8000-000000000004",
               root_work_item_id: "wi_01jebk3m6sfx8b6s3w2yq7x0zv"
             })
  end
end
