defmodule Matara.Work.WorkOrder.BudgetTest do
  use ExUnit.Case, async: true

  alias Matara.Input
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Ids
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
    test "counts the spend for the Work Item and every Work Item above it", ctx do
      {grandchild, wo_id} = {ctx.grandchild, ctx.work_order.id}

      details = %{
        input_tokens: 10,
        output_tokens: 20,
        cache_read_tokens: 30,
        cache_write_tokens: 40,
        model: "claude",
        estimate: true
      }

      assert {:ok,
              [
                %WorkItemSpendReported{
                  work_item_id: ^grandchild,
                  work_order_id: ^wo_id,
                  amount_nano: 7,
                  input_tokens: 10,
                  output_tokens: 20,
                  cache_read_tokens: 30,
                  cache_write_tokens: 40,
                  model: "claude",
                  estimate: true
                }
              ], work_order} = act(ctx.work_order, :report_spend, spend(grandchild, 7, details))

      work_order = act!(work_order, :report_spend, spend(ctx.child, 5))

      assert %{own_spend_nano: 7, spent_nano: 7} = item(work_order, grandchild)
      assert %{own_spend_nano: 5, spent_nano: 12} = item(work_order, ctx.child)
      assert %{own_spend_nano: 0, spent_nano: 12} = item(work_order, ctx.root)
    end

    test "records nothing for no spend", ctx do
      assert {:ok, [], _} = act(ctx.work_order, :report_spend, spend(ctx.child, 0))
    end

    test "refuses spend that would pass 64 bits on the Work Item or above it", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, Input.max_bigint()))

      for id <- [ctx.child, ctx.grandchild] do
        assert {:error,
                {:rule, "amount_nano would exceed 64-bit spend for this item or an ancestor"}} =
                 act(work_order, :report_spend, spend(id, 1))
      end
    end

    test "is not found for a Work Item outside the Work Order", ctx do
      for amount <- [0, 1] do
        assert {:error, {:not_found, _}} =
                 act(ctx.work_order, :report_spend, spend(Ids.new_work_item_id(), amount))
      end
    end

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

    test "pauses each Work Item in work above it whose spend reaches its budget", ctx do
      work_order =
        ctx.work_order
        |> commit(ctx.root)
        |> commit(ctx.child)
        |> act!(:report_spend, spend(ctx.root, 70))

      {child, root} = {ctx.child, ctx.root}

      assert {:ok,
              [
                %WorkItemSpendReported{},
                %WorkItemPaused{work_item_id: ^root, spent_nano: 100, budget_nano: 100}
              ], work_order} = act(work_order, :report_spend, spend(ctx.grandchild, 30))

      assert %{state: :in_handoff} = item(work_order, ctx.grandchild)
      assert %{state: :in_work} = item(work_order, child)
      assert %{state: :paused} = item(work_order, root)

      assert {:ok, [%WorkItemSpendReported{}, %WorkItemPaused{work_item_id: ^child}], _} =
               act(work_order, :report_spend, spend(child, 10))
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
    test "changes the budget", ctx do
      {child, wo_id, user_id} = {ctx.child, ctx.work_order.id, Ecto.UUID.generate()}

      assert {:ok,
              [
                %WorkItemBudgetChanged{
                  work_item_id: ^child,
                  work_order_id: ^wo_id,
                  delta_nano: -15,
                  old_nano: 40,
                  new_nano: 25,
                  changed_by_user_id: ^user_id
                }
              ], work_order} = act(ctx.work_order, :change_budget, budget(child, -15, user_id))

      assert %{budget_nano: 25} = item(work_order, child)
    end

    test "fits an increase in the parent's unallocated budget, less its spend", ctx do
      work_order =
        ctx.work_order
        |> act!(:report_spend, spend(ctx.root, 30))
        |> act!(:report_spend, spend(ctx.child, 10))

      assert {:ok, [%WorkItemBudgetChanged{new_nano: 70}], _} =
               act(work_order, :change_budget, budget(ctx.child, 30))

      assert {:error, {:rule, message}} = act(work_order, :change_budget, budget(ctx.child, 31))

      assert message =~
               ~r/^amount of .* is more than your unallocated budget of .* \(budget .*, spent .*, held by your open items .*\)$/
    end

    test "checks no unallocated budget for a decrease or on a root Work Item", ctx do
      assert {:ok, [%WorkItemBudgetChanged{new_nano: 1_100}], _} =
               act(ctx.work_order, :change_budget, budget(ctx.root, 1_000))

      assert {:ok, [%WorkItemBudgetChanged{new_nano: 1}], _} =
               act(ctx.work_order, :change_budget, budget(ctx.child, -39))
    end

    test "refuses a budget that is not positive or passes 64 bits", ctx do
      for delta <- [-40, -41] do
        assert {:error, {:rule, "delta_nano must change the budget to a positive 64-bit value"}} =
                 act(ctx.work_order, :change_budget, budget(ctx.child, delta))
      end

      assert {:error, {:rule, "delta_nano must change" <> _}} =
               act(ctx.work_order, :change_budget, budget(ctx.root, Input.max_bigint()))
    end

    test "refuses a Work Item that is final", ctx do
      for state <- [:accepted, :cancelled] do
        work_order = put_state(ctx.work_order, ctx.child, state)

        assert {:error, {:rule, message}} = act(work_order, :change_budget, budget(ctx.child, 1))

        assert message ==
                 "Work Item #{ctx.child} is #{state}. You can only add_budget while it is in_handoff or pushed_back or in_work or paused or in_review."
      end
    end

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

    test "resumes only the Work Item whose budget changed", ctx do
      work_order =
        ctx.work_order
        |> commit(ctx.root)
        |> commit(ctx.child)
        |> act!(:report_spend, spend(ctx.child, 40))
        |> act!(:report_spend, spend(ctx.root, 60))

      assert %{state: :paused} = item(work_order, ctx.root)
      assert %{state: :paused} = item(work_order, ctx.child)

      assert {:ok, [%WorkItemBudgetChanged{}, %WorkItemResumed{}], work_order} =
               act(work_order, :change_budget, budget(ctx.root, 50))

      assert %{state: :paused} = item(work_order, ctx.child)
      assert %{state: :in_work} = item(work_order, ctx.root)
    end
  end

  describe "the budget check on commit and reject" do
    test "pauses a Work Item committed with its spend at its budget", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, 40))
      child = ctx.child

      assert {:ok, [%WorkItemCommitted{}, %WorkItemPaused{work_item_id: ^child}], work_order} =
               act(work_order, :commit_work_item, %{work_item_id: child, understanding: "I will"})

      assert %{state: :paused} = item(work_order, child)
    end

    test "leaves a Work Item committed under its budget in work", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, 39))

      assert {:ok, [%WorkItemCommitted{}], _} =
               act(work_order, :commit_work_item, %{work_item_id: ctx.child, understanding: "I"})
    end

    test "pauses a Work Item rejected with its spend at its budget", ctx do
      child = ctx.child

      work_order =
        ctx.work_order
        |> commit(child)
        |> act!(:return_work_item, %{work_item_id: child, result: "Done"})
        |> act!(:report_spend, spend(child, 40))

      assert {:ok, [%WorkItemRejected{}, %WorkItemPaused{work_item_id: ^child}], work_order} =
               act(work_order, :reject_work_item, %{
                 work_item_id: child,
                 reason: "Wrong box",
                 rejected_by_user_id: nil
               })

      assert %{state: :paused, attempt: 2} = item(work_order, child)
    end
  end

  describe "the unallocated budget of a parent" do
    test "subtracts the parent's spend and holds only the unspent budget of children", ctx do
      work_order =
        ctx.work_order
        |> act!(:report_spend, spend(ctx.root, 20))
        |> act!(:report_spend, spend(ctx.child, 15))

      assert {:ok, [%WorkItemCreated{budget_nano: 40}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, Ids.new_work_item_id(), 40)
               )

      assert {:error, {:rule, message}} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, Ids.new_work_item_id(), 41)
               )

      assert message =~ "is more than your unallocated budget"
    end

    test "holds nothing for a child that spent more than its budget", ctx do
      work_order = act!(ctx.work_order, :report_spend, spend(ctx.child, 50))

      assert {:ok, [%WorkItemCreated{budget_nano: 50}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, Ids.new_work_item_id(), 50)
               )
    end
  end
end
