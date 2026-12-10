defmodule Matara.Work.WorkOrder.StatesTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.WorkTexts

  defp act({work_order, events}, action, params) do
    {:ok, new} = apply(WorkOrder, action, [work_order, WorkTexts.refer(params, work_order.id)])
    {Enum.reduce(new, work_order, &WorkOrder.apply_event(&2, &1)), events ++ new}
  end

  test "each event that changes a Work Item's state says the state it ends in" do
    id = Ids.new_work_item_id()
    item = %{work_item_id: id}

    {work_order, events} =
      {%WorkOrder{id: Ids.new_work_order_id()}, []}
      |> act(:submit_work_order, %{
        floor_id: Ecto.UUID.generate(),
        revision_id: Ecto.UUID.generate(),
        station_id: Ecto.UUID.generate(),
        customer_id: nil,
        due_on: nil,
        title: "Delivery",
        request: "Prepare the delivery",
        acceptance: "Delivered",
        profile: "default",
        budget_nano: 100,
        root_work_item_id: id,
        submitted_by_user_id: Ecto.UUID.generate()
      })
      |> act(
        :push_back_work_item,
        Map.merge(item, %{reasons: "Which box?", handoff_rounds: 3})
      )
      |> act(
        :amend_work_item,
        Map.merge(item, %{
          reply: "The small one",
          title: nil,
          request: nil,
          acceptance: nil,
          amended_by_user_id: nil
        })
      )
      |> act(:commit_work_item, Map.put(item, :understanding, "I will"))
      |> act(
        :report_spend,
        Map.merge(item, %{
          amount_nano: 100,
          input_tokens: nil,
          output_tokens: nil,
          cache_read_tokens: nil,
          cache_write_tokens: nil,
          model: nil,
          estimate: nil
        })
      )
      |> act(:change_budget, Map.merge(item, %{delta_nano: 10, changed_by_user_id: nil}))
      |> act(:return_work_item, Map.put(item, :result, "Done"))
      |> act(:reject_work_item, Map.merge(item, %{reason: "No", rejected_by_user_id: nil}))
      |> act(:return_work_item, Map.put(item, :result, "Done again"))
      |> act(:accept_work_item, Map.put(item, :accepted_by_user_id, nil))

    assert for(%{state: state} = event <- events, do: {event.__struct__, state}) == [
             {WorkItemCreated, :in_handoff},
             {WorkItemPushedBack, :pushed_back},
             {WorkItemAmended, :in_handoff},
             {WorkItemCommitted, :in_work},
             {WorkItemPaused, :paused},
             {WorkItemResumed, :in_work},
             {WorkItemReturned, :in_review},
             {WorkItemRejected, :in_work},
             {WorkItemReturned, :in_review},
             {WorkItemAccepted, :accepted}
           ]

    assert work_order.work_items[id].state == :accepted
  end

  test "a cancelled Work Item's event says it is cancelled" do
    id = Ids.new_work_item_id()

    {work_order, events} =
      {%WorkOrder{id: Ids.new_work_order_id()}, []}
      |> act(:submit_work_order, %{
        floor_id: Ecto.UUID.generate(),
        revision_id: Ecto.UUID.generate(),
        station_id: Ecto.UUID.generate(),
        customer_id: nil,
        due_on: nil,
        title: "Delivery",
        request: "Prepare the delivery",
        acceptance: nil,
        profile: "default",
        budget_nano: 100,
        root_work_item_id: id,
        submitted_by_user_id: Ecto.UUID.generate()
      })
      |> act(:cancel_work_item, %{work_item_id: id, reason: nil, cancelled_by_user_id: nil})

    assert %WorkItemCancelled{state: :cancelled} = List.last(events)
    assert work_order.work_items[id].state == :cancelled
  end
end
