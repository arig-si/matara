defmodule Matara.Work.CodecTest do
  use ExUnit.Case, async: true

  alias EventSourcing.EventData
  alias EventSourcing.RecordedEvent
  alias Matara.Ids
  alias Matara.Work.Codec
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.Attachment
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Events.WorkPartCreated
  alias Matara.Work.Events.WorkPartUpdated

  defp stored(%EventData{event_type: type, data: data}),
    do: %RecordedEvent{event_type: type, data: data |> Jason.encode!() |> Jason.decode!()}

  test "stores each event under its type and loads it back" do
    work_order_id = Ids.new_work_order_id()
    work_item_id = Ids.new_work_item_id()

    events = [
      {"work_order.created",
       %WorkOrderCreated{
         work_order_id: work_order_id,
         floor_id: Ids.new_floor_id(),
         revision_id: Ids.new_revision_id(),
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
         state: :in_handoff,
         work_item_id: work_item_id,
         work_order_id: work_order_id,
         station_id: Ecto.UUID.generate(),
         title: "Delivery",
         request_text_id: Ecto.UUID.generate(),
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
      {"work_item.committed",
       %WorkItemCommitted{state: :in_work, understanding_text_id: Ecto.UUID.generate()}},
      {"work_item.pushed_back",
       %WorkItemPushedBack{
         state: :pushed_back,
         reasons_text_id: Ecto.UUID.generate(),
         round: 1,
         rounds: 5
       }},
      {"work_item.amended",
       %WorkItemAmended{
         state: :in_handoff,
         reply_text_id: Ecto.UUID.generate(),
         title: "Delivery home",
         acceptance_text_id: Ecto.UUID.generate(),
         rounds_reset: true,
         amended_by_user_id: user_id
       }},
      {"work_item.returned",
       %WorkItemReturned{state: :in_review, result_text_id: Ecto.UUID.generate(), attempt: 2}},
      {"work_item.accepted",
       %WorkItemAccepted{state: :accepted, attempt: 2, accepted_by_user_id: user_id}},
      {"work_item.rejected",
       %WorkItemRejected{state: :in_work, reason_text_id: Ecto.UUID.generate(), attempt: 1}},
      {"work_item.cancelled",
       %WorkItemCancelled{
         state: :cancelled,
         cancelled_with: Ids.new_work_item_id(),
         reason_text_id: Ecto.UUID.generate(),
         cancelled_by_user_id: user_id
       }},
      {"work_item.created",
       %WorkItemCreated{
         state: :in_handoff,
         parent_id: Ids.new_work_item_id(),
         station_id: Ecto.UUID.generate(),
         customer_station_id: Ecto.UUID.generate(),
         title: "Packing",
         request_text_id: Ecto.UUID.generate(),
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
      {"work_item.paused", %WorkItemPaused{state: :paused, spent_nano: 40, budget_nano: 40}},
      {"work_item.resumed", %WorkItemResumed{state: :in_work, spent_nano: 40, budget_nano: 50}}
    ]

    for {type, event} <- events do
      event = struct!(event, ids)
      assert %EventData{event_type: ^type} = data = Codec.encode(event)
      assert Codec.decode(stored(data)) == event
    end
  end

  test "stores references to attachments, and loads them back" do
    ids = %{work_order_id: Ids.new_work_order_id(), work_item_id: Ids.new_work_item_id()}

    attachments = [
      %Attachment{label: "Address", file_sha256: String.duplicate("a", 64)},
      %Attachment{label: "Map", url: "https://example.com/map"}
    ]

    events = [
      {"work_item.created",
       %WorkItemCreated{
         state: :in_handoff,
         station_id: Ecto.UUID.generate(),
         title: "Delivery",
         request_text_id: Ecto.UUID.generate(),
         budget_nano: 100,
         attachments: attachments
       }},
      {"work_item.returned",
       %WorkItemReturned{
         state: :in_review,
         result_text_id: Ecto.UUID.generate(),
         attempt: 1,
         attachments: attachments
       }}
    ]

    for {type, event} <- events do
      event = struct!(event, ids)
      assert %EventData{event_type: ^type} = data = Codec.encode(event)
      assert Codec.decode(stored(data)) == event
    end
  end

  test "loads an event stored without attachments as having none" do
    data = Codec.encode(%WorkItemReturned{state: :in_review, attempt: 1})
    data = %{data | data: Map.delete(data.data, :attachments)}

    assert %WorkItemReturned{attachments: []} = Codec.decode(stored(data))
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
         text_id: Ecto.UUID.generate(),
         wait: true,
         regarding_id: Ids.new_ask_id()
       }},
      {"ask.asked",
       %AskAsked{
         asking_work_item_id: Ids.new_work_item_id(),
         asking_station_id: Ecto.UUID.generate(),
         asked_to_kind: :user,
         asked_to_id: Ecto.UUID.generate(),
         text_id: Ecto.UUID.generate(),
         wait: false
       }},
      {"ask.answered",
       %AskAnswered{
         answer_text_id: Ecto.UUID.generate(),
         answered_by_user_id: Ecto.UUID.generate()
       }},
      {"ask.closed", %AskClosed{reason: :accepted}},
      {"ask.closed", %AskClosed{reason: :cancelled}}
    ]

    for {type, event} <- events do
      event = struct!(event, ids)
      assert %EventData{event_type: ^type} = data = Codec.encode(event)
      assert Codec.decode(stored(data)) == event
    end
  end

  test "stores the Work Part events under their types and loads them back" do
    ids = %{work_order_id: Ids.new_work_order_id(), work_item_id: Ids.new_work_item_id()}
    at = ~U[2026-12-24 10:00:00.000000Z]

    events = [
      {"work_part.created",
       %WorkPartCreated{
         key: "build",
         title: "Build on it",
         depends_on: ["core"],
         position: 1,
         created_at: at
       }},
      {"work_part.updated", %WorkPartUpdated{key: "build", state: :done, updated_at: at}},
      {"work_part.updated", %WorkPartUpdated{key: "build", depends_on: [], updated_at: at}}
    ]

    for {type, event} <- events do
      event = struct!(event, ids)
      assert %EventData{event_type: ^type} = data = Codec.encode(event)
      assert Codec.decode(stored(data)) == event
    end
  end

  test "loads an event stored with plain Floor and Revision UUIDs" do
    floor_id = Ids.new_floor_id()
    revision_id = Ids.new_revision_id()

    stored = %RecordedEvent{
      event_type: "work_order.created",
      data: %{"floor_id" => TypeID.uuid(floor_id), "revision_id" => TypeID.uuid(revision_id)}
    }

    assert %WorkOrderCreated{floor_id: ^floor_id, revision_id: ^revision_id} =
             Codec.decode(stored)
  end

  test "stores ids as TypeID strings" do
    id = Ids.new_work_order_id()
    data = %WorkOrderSubmitted{work_order_id: id} |> Codec.encode() |> stored()

    assert data.data["work_order_id"] == to_string(id)
    assert data.data["work_order_id"] =~ ~r/^#{Ids.work_order_prefix()}_/
  end
end
