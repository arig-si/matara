defmodule Matara.Work.Evented.CodecTest do
  use ExUnit.Case, async: true

  alias Matara.EventStore.{EventData, RecordedEvent}
  alias Matara.Work.Ids

  alias Matara.Work.Events.{
    AskAnswered,
    AskAsked,
    AskClosed,
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemBudgetChanged,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemCursorMoved,
    WorkItemPaused,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemResumed,
    WorkItemReturned,
    WorkItemSpendReported,
    WorkOrderCreated,
    WorkOrderSubmitted
  }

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

  test "stores the handoff, review, child and cancel events under their types and loads them back" do
    ids = %{work_order_id: Ids.new_work_order_id(), work_item_id: Ids.new_work_item_id()}
    user_id = Ecto.UUID.generate()

    events = [
      {"work_item.committed", %WorkItemCommitted{understanding: "I will deliver"}},
      {"work_item.pushed_back", %WorkItemPushedBack{reasons: "Which?", round: 1, rounds: 5}},
      {"work_item.amended",
       %WorkItemAmended{
         reply: "Home",
         title: "Delivery home",
         acceptance: "",
         rounds_reset: true,
         amended_by_user_id: user_id
       }},
      {"work_item.returned", %WorkItemReturned{result: "Delivered", attempt: 2}},
      {"work_item.accepted", %WorkItemAccepted{attempt: 2, accepted_by_user_id: user_id}},
      {"work_item.rejected", %WorkItemRejected{reason: "Wrong door", attempt: 1}},
      {"work_item.cancelled",
       %WorkItemCancelled{
         cancelled_with: Ids.new_work_item_id(),
         reason: "Not needed",
         cancelled_by_user_id: user_id
       }},
      {"work_item.created",
       %WorkItemCreated{
         parent_id: Ids.new_work_item_id(),
         station_id: Ecto.UUID.generate(),
         customer_station_id: Ecto.UUID.generate(),
         title: "Packing",
         request: "Pack the delivery",
         budget_nano: 40
       }}
    ]

    for {type, event} <- events do
      event = struct!(event, ids)
      assert %EventData{event_type: ^type} = data = Codec.encode(event)
      assert Codec.decode(stored(data)) == event
    end
  end

  test "stores the spend and budget events under their types and loads them back" do
    ids = %{work_order_id: Ids.new_work_order_id(), work_item_id: Ids.new_work_item_id()}

    events = [
      {"work_item.spend_reported",
       %WorkItemSpendReported{
         amount_nano: 25,
         input_tokens: 10,
         output_tokens: 20,
         cache_read_tokens: 30,
         cache_write_tokens: 40,
         model: "claude",
         estimate: false
       }},
      {"work_item.spend_reported", %WorkItemSpendReported{amount_nano: 25}},
      {"work_item.budget_changed",
       %WorkItemBudgetChanged{
         delta_nano: -10,
         old_nano: 40,
         new_nano: 30,
         changed_by_user_id: Ecto.UUID.generate()
       }},
      {"work_item.paused", %WorkItemPaused{spent_nano: 40, budget_nano: 40}},
      {"work_item.resumed", %WorkItemResumed{spent_nano: 40, budget_nano: 50}}
    ]

    for {type, event} <- events do
      event = struct!(event, ids)
      assert %EventData{event_type: ^type} = data = Codec.encode(event)
      assert Codec.decode(stored(data)) == event
    end
  end

  test "stores the Ask events under their types and loads them back" do
    ids = %{
      ask_id: Ids.new_ask_id(),
      work_order_id: Ids.new_work_order_id(),
      work_item_id: Ids.new_work_item_id()
    }

    events = [
      {"ask.asked",
       %AskAsked{
         asking_work_item_id: Ids.new_work_item_id(),
         asking_station_id: Ecto.UUID.generate(),
         asked_to_kind: :station,
         asked_to_id: Ecto.UUID.generate(),
         asked_to_work_item_id: Ids.new_work_item_id(),
         text: "Which door?",
         wait: true,
         regarding_id: Ids.new_ask_id()
       }},
      {"ask.asked",
       %AskAsked{
         asking_work_item_id: Ids.new_work_item_id(),
         asking_station_id: Ecto.UUID.generate(),
         asked_to_kind: :user,
         asked_to_id: Ecto.UUID.generate(),
         text: "Which door?",
         wait: false
       }},
      {"ask.answered",
       %AskAnswered{answer: "The back door", answered_by_user_id: Ecto.UUID.generate()}},
      {"ask.closed", %AskClosed{reason: :accepted}},
      {"ask.closed", %AskClosed{reason: :cancelled}}
    ]

    for {type, event} <- events do
      event = struct!(event, ids)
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

  test "stores a cursor move under its type and loads it back" do
    event = %WorkItemCursorMoved{
      work_order_id: Ids.new_work_order_id(),
      work_item_id: Ids.new_work_item_id(),
      from: 3,
      to: 7
    }

    assert %EventData{event_type: "work_item.cursor_moved"} = data = Codec.encode(event)
    assert Codec.decode(stored(data)) == event
  end
end
