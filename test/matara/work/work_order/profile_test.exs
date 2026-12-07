defmodule Matara.Work.WorkOrder.ProfileTest do
  use ExUnit.Case, async: true

  alias Matara.WorkTexts
  alias Matara.Work.Events.WorkItemProfileChanged
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder

  setup do
    root = Ids.new_work_item_id()
    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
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
            root_work_item_id: root,
            submitted_by_user_id: Ecto.UUID.generate()
          },
          work_order_id
        )
      )

    %{work_order: rebuild(%WorkOrder{}, events), root: root, user_id: Ecto.UUID.generate()}
  end

  defp rebuild(work_order, events),
    do: Enum.reduce(events, work_order, &WorkOrder.apply_event(&2, &1))

  defp change(work_order, root, user_id),
    do:
      WorkOrder.change_profile(work_order, %{
        work_item_id: root,
        profile: "large",
        changed_by_user_id: user_id
      })

  test "changes the profile of a Work Item", %{work_order: work_order, root: root} = ctx do
    user_id = ctx.user_id

    assert {:ok,
            [
              %WorkItemProfileChanged{
                work_item_id: ^root,
                old_profile: "default",
                profile: "large",
                changed_by_user_id: ^user_id
              }
            ] = events} = change(work_order, root, user_id)

    assert rebuild(work_order, events).work_items[root].profile == "large"
  end

  test "refuses to change the profile of an ended Work Item", %{work_order: work_order} = ctx do
    {:ok, events} =
      WorkOrder.cancel_work_item(work_order, %{
        work_item_id: ctx.root,
        reason_text_id: nil,
        cancelled_by_user_id: nil
      })

    assert {:error, {:rule, message}} = change(rebuild(work_order, events), ctx.root, ctx.user_id)

    assert message ==
             "Work Item #{ctx.root} is cancelled. You can only change the profile while it is " <>
               "in_handoff or pushed_back or in_work or paused or in_review."
  end
end
