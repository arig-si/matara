defmodule Matara.Work.WorkOrder.ProfileTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.WorkItemProfileChanged
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.WorkTexts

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

  test "still applies a Profile change stored before changes were removed", ctx do
    event = %WorkItemProfileChanged{
      work_item_id: ctx.root,
      work_order_id: ctx.work_order.id,
      old_profile: "default",
      profile: "large",
      changed_by_user_id: ctx.user_id
    }

    assert rebuild(ctx.work_order, [event]).work_items[ctx.root].profile == "large"
  end
end
