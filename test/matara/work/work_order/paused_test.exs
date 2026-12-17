defmodule Matara.Work.WorkOrder.PausedTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.WorkTexts

  setup do
    parent = Ids.new_work_item_id()
    child = Ids.new_work_item_id()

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
            root_work_item_id: parent,
            submitted_by_user_id: Ecto.UUID.generate()
          },
          work_order_id
        )
      )

    work_order =
      %WorkOrder{}
      |> rebuild(events)
      |> commit(parent)
      |> act!(:create_child_work_item, %{
        work_item_id: parent,
        child_work_item_id: child,
        station_id: Ecto.UUID.generate(),
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        profile: "default",
        budget_nano: 40
      })

    %{work_order: work_order, parent: parent, child: child}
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

  defp commit(work_order, id),
    do: act!(work_order, :commit_work_item, %{work_item_id: id, understanding: "I will"})

  defp push_back(work_order, id) do
    act!(work_order, :push_back_work_item, %{
      work_item_id: id,
      reasons: "Which box?",
      handoff_rounds: 3
    })
  end

  defp return(work_order, id) do
    work_order
    |> commit(id)
    |> act!(:return_work_item, %{work_item_id: id, result: "Done"})
  end

  defp pause(work_order, id) do
    work_order = act!(work_order, :report_spend, spend(id, work_order.work_items[id].budget_nano))
    %{state: :paused} = work_order.work_items[id]
    work_order
  end

  defp spend(id, amount) do
    %{
      work_item_id: id,
      amount_nano: amount,
      input_tokens: nil,
      output_tokens: nil,
      cache_read_tokens: nil,
      cache_write_tokens: nil,
      model: nil,
      estimate: nil
    }
  end

  defp amend(id) do
    %{
      work_item_id: id,
      reply: "The small box",
      title: nil,
      request: nil,
      acceptance: nil,
      amended_by_user_id: nil
    }
  end

  defp accept(id), do: %{work_item_id: id, accepted_by_user_id: nil}

  defp reject(id), do: %{work_item_id: id, reason: "Wrong box", rejected_by_user_id: nil}

  defp cancel(id), do: %{work_item_id: id, reason: nil, cancelled_by_user_id: nil}

  defp budget(id, delta), do: %{work_item_id: id, delta_nano: delta, changed_by_user_id: nil}

  defp ask(id, ask_to) do
    %{
      work_item_id: id,
      ask_to: ask_to,
      ask_id: Ids.new_ask_id(),
      text: "Which door?",
      wait: false,
      regarding_id: nil,
      asked_at: DateTime.utc_now()
    }
  end

  defp answer(ask_id) do
    %{
      ask_id: ask_id,
      answer: "The back door",
      answered_by_user_id: nil,
      answered_at: DateTime.utc_now()
    }
  end

  defp paused_refusal(id) do
    {:error,
     {:rule,
      "Work Item #{id} is paused because its budget ran out. Its customer must raise its budget above its current spend before you can make changes."}}
  end

  describe "a Work Item whose parent is paused" do
    test "cannot be amended", ctx do
      work_order = ctx.work_order |> push_back(ctx.child) |> pause(ctx.parent)

      assert act(work_order, :amend_work_item, amend(ctx.child)) == paused_refusal(ctx.parent)
    end

    test "cannot be accepted", ctx do
      work_order = ctx.work_order |> return(ctx.child) |> pause(ctx.parent)

      assert act(work_order, :accept_work_item, accept(ctx.child)) == paused_refusal(ctx.parent)
    end

    test "cannot be rejected", ctx do
      work_order = ctx.work_order |> return(ctx.child) |> pause(ctx.parent)

      assert act(work_order, :reject_work_item, reject(ctx.child)) == paused_refusal(ctx.parent)
    end

    test "can be cancelled", ctx do
      work_order = pause(ctx.work_order, ctx.parent)

      assert {:ok, [%WorkItemCancelled{}], _} =
               act(work_order, :cancel_work_item, cancel(ctx.child))
    end

    test "cannot have its budget changed", ctx do
      work_order = pause(ctx.work_order, ctx.parent)

      assert act(work_order, :change_budget, budget(ctx.child, -1)) == paused_refusal(ctx.parent)
    end

    test "cannot have its supplier asked", ctx do
      work_order = pause(ctx.work_order, ctx.parent)

      assert act(work_order, :ask, ask(ctx.child, :supplier)) == paused_refusal(ctx.parent)
    end
  end

  describe "an Ask addressed to a paused Work Item" do
    test "cannot be answered", ctx do
      from_child = ask(ctx.child, :customer)
      to_child = ask(ctx.child, :supplier)

      work_order =
        ctx.work_order
        |> commit(ctx.child)
        |> act!(:ask, from_child)
        |> act!(:ask, to_child)
        |> pause(ctx.child)
        |> pause(ctx.parent)

      assert act(work_order, :answer_ask, answer(from_child.ask_id)) == paused_refusal(ctx.parent)
      assert act(work_order, :answer_ask, answer(to_child.ask_id)) == paused_refusal(ctx.child)
    end
  end

  describe "a paused Work Item" do
    setup ctx do
      %{work_order: ctx.work_order |> commit(ctx.child) |> pause(ctx.child)}
    end

    test "can be cancelled", ctx do
      assert {:ok, [%WorkItemCancelled{}], _} =
               act(ctx.work_order, :cancel_work_item, cancel(ctx.child))
    end

    test "can be amended", ctx do
      assert {:ok, [%WorkItemAmended{}], _} =
               act(ctx.work_order, :amend_work_item, amend(ctx.child))
    end

    test "can have its budget changed", ctx do
      assert {:ok, [%WorkItemBudgetChanged{}], _} =
               act(ctx.work_order, :change_budget, budget(ctx.child, -1))
    end

    test "can have its supplier asked", ctx do
      assert {:ok, [%AskAsked{}], _} = act(ctx.work_order, :ask, ask(ctx.child, :supplier))
    end

    test "can have spend reported on it", ctx do
      assert {:ok, [%WorkItemSpendReported{}], _} =
               act(ctx.work_order, :report_spend, spend(ctx.child, 1))
    end
  end
end
