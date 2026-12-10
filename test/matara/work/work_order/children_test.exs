defmodule Matara.Work.WorkOrder.ChildrenTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.WorkItem
  alias Matara.WorkTexts

  setup do
    station_id = Ecto.UUID.generate()
    root = Ids.new_work_item_id()

    work_order_id = Ids.new_work_order_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{id: work_order_id},
        WorkTexts.refer(
          %{
            floor_id: Ecto.UUID.generate(),
            revision_id: Ecto.UUID.generate(),
            station_id: station_id,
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

    %{
      work_order: rebuild(%WorkOrder{}, events),
      root: root,
      station_id: station_id,
      user_id: Ecto.UUID.generate()
    }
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

  defp child_params(parent_id, edits \\ %{}) do
    Map.merge(
      %{
        work_item_id: parent_id,
        child_work_item_id: Ids.new_work_item_id(),
        station_id: Ecto.UUID.generate(),
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        profile: "default",
        budget_nano: 40
      },
      edits
    )
  end

  defp add_child(work_order, parent_id, edits \\ %{}) do
    params = child_params(parent_id, edits)
    work_order = act!(work_order, :create_child_work_item, params)
    {work_order, work_order.work_items[params.child_work_item_id]}
  end

  defp put_state(work_order, id, state), do: put_in(work_order.work_items[id].state, state)

  defp cancel_params(id, reason \\ nil, user_id \\ nil),
    do: %{work_item_id: id, reason: reason, cancelled_by_user_id: user_id}

  describe "create_child_work_item/2" do
    test "creates a child Work Item for another Station in handoff", ctx do
      params = child_params(ctx.root)
      %{child_work_item_id: child, station_id: station_id} = params
      {root, parent_station} = {ctx.root, ctx.station_id}
      wo_id = ctx.work_order.id
      request = WorkTexts.text_id(wo_id, "Pack the delivery")

      assert {:ok,
              [
                %WorkItemCreated{
                  work_item_id: ^child,
                  work_order_id: ^wo_id,
                  parent_id: ^root,
                  station_id: ^station_id,
                  customer_station_id: ^parent_station,
                  title: "Packing",
                  request_text_id: ^request,
                  acceptance_text_id: nil,
                  profile: "default",
                  budget_nano: 40
                }
              ], work_order} = act(ctx.work_order, :create_child_work_item, params)

      assert %WorkItem{
               parent_id: ^root,
               customer_station_id: ^parent_station,
               state: :in_handoff,
               attempt: 1
             } = work_order.work_items[child]
    end

    test "creates a grandchild under a child", ctx do
      {work_order, child} = add_child(ctx.work_order, ctx.root)
      child_id = child.id
      child_station = child.station_id

      assert {:ok, [%WorkItemCreated{parent_id: ^child_id, customer_station_id: ^child_station}],
              _work_order} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(child.id, %{budget_nano: 40})
               )
    end

    test "creates a child only in handoff, push back or work", ctx do
      for state <- [:in_handoff, :pushed_back, :in_work] do
        work_order = put_state(ctx.work_order, ctx.root, state)

        assert {:ok, [%WorkItemCreated{}], _} =
                 act(work_order, :create_child_work_item, child_params(ctx.root))
      end

      for state <- [:paused, :in_review, :accepted, :cancelled] do
        work_order = put_state(ctx.work_order, ctx.root, state)

        assert {:error, {:rule, message}} =
                 act(work_order, :create_child_work_item, child_params(ctx.root))

        assert message ==
                 "Work Item #{ctx.root} is #{state}. You can only create_work_item while it is in_handoff or pushed_back or in_work."
      end
    end

    test "is not found for a parent outside the Work Order", ctx do
      missing = Ids.new_work_item_id()

      assert {:error, {:not_found, _message}} =
               act(ctx.work_order, :create_child_work_item, child_params(missing))
    end
  end

  describe "the budget of a child" do
    test "may take all of the parent's unallocated budget", ctx do
      {work_order, _} = add_child(ctx.work_order, ctx.root, %{budget_nano: 60})

      assert {:ok, [%WorkItemCreated{budget_nano: 40}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 40})
               )
    end

    test "must fit in the budget its open siblings leave", ctx do
      {work_order, _} = add_child(ctx.work_order, ctx.root, %{budget_nano: 60})

      assert {:error, {:rule, message}} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 41})
               )

      assert message =~ "is more than your unallocated budget of"
      assert message =~ "held by your open items"
    end

    test "is not held by accepted or cancelled siblings", ctx do
      {work_order, first} = add_child(ctx.work_order, ctx.root, %{budget_nano: 60})
      {work_order, second} = add_child(work_order, ctx.root, %{budget_nano: 40})

      work_order =
        work_order
        |> put_state(first.id, :accepted)
        |> put_state(second.id, :cancelled)

      assert {:ok, [%WorkItemCreated{budget_nano: 100}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 100})
               )
    end

    test "is not held by grandchildren", ctx do
      {work_order, child} = add_child(ctx.work_order, ctx.root, %{budget_nano: 50})

      {work_order, _} =
        add_child(work_order, child.id, %{budget_nano: 50})

      assert {:ok, [%WorkItemCreated{budget_nano: 50}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 50})
               )
    end
  end

  describe "cancel_work_item/2" do
    setup ctx do
      {work_order, a} = add_child(ctx.work_order, ctx.root, %{budget_nano: 30})
      {work_order, b} = add_child(work_order, ctx.root, %{budget_nano: 30})
      {work_order, a1} = add_child(work_order, a.id, %{budget_nano: 10})
      {work_order, a2} = add_child(work_order, a.id, %{budget_nano: 10})
      {work_order, a2x} = add_child(work_order, a2.id, %{budget_nano: 5})

      %{work_order: work_order, a: a.id, b: b.id, a1: a1.id, a2: a2.id, a2x: a2x.id}
    end

    test "cancels the Work Item and every open one below it, one event each", ctx do
      work_order = put_state(ctx.work_order, ctx.a1, :accepted)
      {root, a, b, a2, a2x} = {ctx.root, ctx.a, ctx.b, ctx.a2, ctx.a2x}
      user_id = ctx.user_id
      reason = WorkTexts.text_id(work_order.id, "Not needed")

      assert {:ok, events, work_order} =
               act(work_order, :cancel_work_item, cancel_params(root, "Not needed", user_id))

      assert [
               %WorkItemCancelled{work_item_id: ^root},
               %WorkItemCancelled{work_item_id: ^a},
               %WorkItemCancelled{work_item_id: ^a2},
               %WorkItemCancelled{work_item_id: ^a2x},
               %WorkItemCancelled{work_item_id: ^b}
             ] = events

      for event <- events do
        assert %WorkItemCancelled{
                 cancelled_with: ^root,
                 reason_text_id: ^reason,
                 cancelled_by_user_id: ^user_id
               } = event
      end

      assert %{state: :accepted} = work_order.work_items[ctx.a1]

      for id <- [root, a, b, a2, a2x],
          do: assert(%{state: :cancelled} = work_order.work_items[id])
    end

    test "cancels a child and leaves the rest", ctx do
      a = ctx.a
      a_item = ctx.work_order.work_items[a]

      assert {:ok, events, work_order} =
               act(ctx.work_order, :cancel_work_item, cancel_params(a))

      assert Enum.map(events, & &1.work_item_id) == [a, ctx.a1, ctx.a2, ctx.a2x]
      assert Enum.all?(events, &match?(%{cancelled_with: ^a, cancelled_by_user_id: nil}, &1))
      assert %{state: :in_handoff} = work_order.work_items[ctx.root]
      assert %{state: :in_handoff} = work_order.work_items[ctx.b]
      assert a_item.customer_station_id == ctx.station_id
    end

    test "frees the budget the cancelled children held", ctx do
      work_order = act!(ctx.work_order, :cancel_work_item, cancel_params(ctx.a))

      assert {:ok, [%WorkItemCreated{budget_nano: 70}], _} =
               act(
                 work_order,
                 :create_child_work_item,
                 child_params(ctx.root, %{budget_nano: 70})
               )
    end

    test "refuses a Work Item that is final", ctx do
      for state <- [:accepted, :cancelled] do
        work_order = put_state(ctx.work_order, ctx.a, state)

        assert {:error, {:rule, message}} =
                 act(work_order, :cancel_work_item, cancel_params(ctx.a))

        assert message == "Work Item #{ctx.a} can no longer be cancelled because it is #{state}."
      end
    end

    test "is not found for a Work Item outside the Work Order", ctx do
      assert {:error, {:not_found, _}} =
               act(
                 ctx.work_order,
                 :cancel_work_item,
                 cancel_params(Ids.new_work_item_id())
               )
    end
  end
end
