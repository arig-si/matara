defmodule Matara.Work.WorkOrder.BudgetTest do
  use ExUnit.Case, async: true

  alias Matara.Ids
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.WorkOrder
  alias Matara.WorkTexts

  setup do
    root = Ids.new_work_item_id()
    child = Ids.new_work_item_id()
    grandchild = Ids.new_work_item_id()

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
            acceptance: "Delivered",
            profile: "default",
            budget_nano: 100,
            root_work_item_id: root,
            submitted_by_user_id: Ecto.UUID.generate()
          },
          work_order_id
        )
      )

    work_order =
      %WorkOrder{}
      |> rebuild(events)
      |> act!(:create_child_work_item, child_params(root, child, 40))
      |> act!(:create_child_work_item, child_params(child, grandchild, 20))

    %{work_order: work_order, root: root, child: child, grandchild: grandchild}
  end

  defp rebuild(work_order, events),
    do: Enum.reduce(events, work_order, &WorkOrder.apply_event(&2, &1))

  defp act(work_order, action, params) do
    with {:ok, events} <-
           apply(WorkOrder, action, [work_order, WorkTexts.refer(params, work_order.id)]),
         do: {:ok, events, rebuild(work_order, events)}
  end

  defp act!(work_order, action, params) do
    {:ok, _events, work_order} = act(work_order, action, params)
    work_order
  end

  defp child_params(parent_id, id, budget) do
    %{
      work_item_id: parent_id,
      child_work_item_id: id,
      station_id: Ecto.UUID.generate(),
      title: "Packing",
      request: "Pack the delivery",
      acceptance: nil,
      profile: "default",
      budget_nano: budget
    }
  end

  defp spend(id, amount, details \\ %{}) do
    Map.merge(
      %{
        work_item_id: id,
        amount_nano: amount,
        input_tokens: nil,
        output_tokens: nil,
        cache_read_tokens: nil,
        cache_write_tokens: nil,
        model: nil,
        estimate: nil
      },
      details
    )
  end

  defp budget(id, delta, user_id \\ nil),
    do: %{work_item_id: id, delta_nano: delta, changed_by_user_id: user_id}

  defp commit(work_order, id),
    do: act!(work_order, :commit_work_item, %{work_item_id: id, understanding: "I will"})

  defp put_state(work_order, id, state), do: put_in(work_order.work_items[id].state, state)

  defp item(work_order, id), do: work_order.work_items[id]

  describe "report_spend/2" do
    test "pauses a Work Item in work whose spend reaches its budget", ctx do
      work_order = commit(ctx.work_order, ctx.grandchild)
      grandchild = ctx.grandchild

      assert {:ok, [%WorkItemSpendReported{}], work_order} =
               act(work_order, :report_spend, spend(grandchild, 19))

      assert {:ok,
              [
                %WorkItemSpendReported{},
                %WorkItemPaused{work_item_id: ^grandchild, spent_nano: 20, budget_nano: 20}
              ], work_order} = act(work_order, :report_spend, spend(grandchild, 1))

      assert %{state: :paused} = item(work_order, grandchild)

      assert {:ok, [%WorkItemSpendReported{}], work_order} =
               act(work_order, :report_spend, spend(grandchild, 1))

      assert %{state: :paused, spent_nano: 21} = item(work_order, grandchild)
    end

    test "pauses no Work Item outside work", ctx do
      for state <- [:in_handoff, :pushed_back, :in_review, :accepted, :cancelled] do
        work_order = put_state(ctx.work_order, ctx.child, state)

        assert {:ok, [%WorkItemSpendReported{}], work_order} =
                 act(work_order, :report_spend, spend(ctx.child, 50))

        assert %{state: ^state} = item(work_order, ctx.child)
      end
    end
  end

  describe "change_budget/2" do
    test "resumes a paused Work Item when its budget is raised above its spend", ctx do
      work_order =
        ctx.work_order
        |> commit(ctx.child)
        |> act!(:report_spend, spend(ctx.child, 40))

      child = ctx.child
      assert %{state: :paused} = item(work_order, child)

      assert {:ok, [%WorkItemBudgetChanged{}], work_order} =
               act(work_order, :change_budget, budget(child, -1))

      assert {:ok, [%WorkItemBudgetChanged{}, %WorkItemResumed{work_item_id: ^child}], work_order} =
               act(work_order, :change_budget, budget(child, 2))

      assert %{state: :in_work, budget_nano: 41} = item(work_order, child)
    end

    test "keeps a Work Item paused while its budget is not above its spend", ctx do
      work_order =
        ctx.work_order
        |> commit(ctx.child)
        |> act!(:report_spend, spend(ctx.child, 45))

      assert {:ok, [%WorkItemBudgetChanged{}], work_order} =
               act(work_order, :change_budget, budget(ctx.child, 5))

      assert %{state: :paused} = item(work_order, ctx.child)
    end

    test "pauses a Work Item in work when its budget is lowered to its spend", ctx do
      work_order =
        ctx.work_order
        |> commit(ctx.child)
        |> act!(:report_spend, spend(ctx.child, 30))

      child = ctx.child

      assert {:ok, [%WorkItemBudgetChanged{}, %WorkItemPaused{work_item_id: ^child}], _} =
               act(work_order, :change_budget, budget(child, -10))
    end
  end
end
