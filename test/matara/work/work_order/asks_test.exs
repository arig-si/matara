defmodule Matara.Work.WorkOrder.AsksTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.Ask
  alias Matara.WorkTexts

  setup do
    station_id = Ecto.UUID.generate()
    root = Ids.new_work_item_id()
    submitted_by = Ecto.UUID.generate()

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
            submitted_by_user_id: submitted_by
          },
          work_order_id
        )
      )

    work_order = rebuild(%WorkOrder{}, events)
    child = Ids.new_work_item_id()
    child_station = Ecto.UUID.generate()

    work_order =
      act!(work_order, :create_child_work_item, %{
        work_item_id: root,
        child_work_item_id: child,
        station_id: child_station,
        title: "Packing",
        request: "Pack the delivery",
        acceptance: nil,
        profile: "default",
        budget_nano: 40
      })

    %{
      work_order: work_order,
      root: root,
      child: child,
      station_id: station_id,
      child_station: child_station,
      submitted_by: submitted_by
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

  defp ask_params(work_item_id, ask_to, edits \\ %{}) do
    Map.merge(
      %{
        work_item_id: work_item_id,
        ask_to: ask_to,
        ask_id: Ids.new_ask_id(),
        text: "Which door?",
        wait: false,
        regarding_id: nil,
        asked_at: DateTime.utc_now()
      },
      edits
    )
  end

  defp add_ask(work_order, work_item_id, ask_to, edits \\ %{}) do
    params = ask_params(work_item_id, ask_to, edits)
    {act!(work_order, :ask, params), params.ask_id}
  end

  defp answer_params(ask_id, user_id \\ nil),
    do: %{
      ask_id: ask_id,
      answer: "The back door",
      answered_by_user_id: user_id,
      answered_at: DateTime.utc_now()
    }

  defp put_state(work_order, id, state), do: put_in(work_order.work_items[id].state, state)

  describe "ask/2" do
    test "lets the supplier of a root Work Item ask the member who submitted it", ctx do
      params = ask_params(ctx.root, :customer, %{wait: true})
      {ask_id, root, station, user} = {params.ask_id, ctx.root, ctx.station_id, ctx.submitted_by}
      wo_id = ctx.work_order.id
      text = WorkTexts.text_id(wo_id, "Which door?")

      assert {:ok,
              [
                %AskAsked{
                  ask_id: ^ask_id,
                  work_order_id: ^wo_id,
                  work_item_id: ^root,
                  asking_work_item_id: ^root,
                  asking_station_id: ^station,
                  asked_to_kind: :user,
                  asked_to_id: ^user,
                  asked_to_work_item_id: nil,
                  text_id: ^text,
                  wait: true,
                  regarding_id: nil
                }
              ], work_order} = act(ctx.work_order, :ask, params)

      assert %Ask{id: ^ask_id, work_item_id: ^root, state: :open, wait: true} =
               work_order.asks[ask_id]

      assert work_order.work_items[root].ask_ids == [ask_id]
    end

    test "lets the supplier of a child ask the runner of its parent", ctx do
      {child, root, station, child_station} =
        {ctx.child, ctx.root, ctx.station_id, ctx.child_station}

      assert {:ok,
              [
                %AskAsked{
                  work_item_id: ^child,
                  asking_work_item_id: ^child,
                  asking_station_id: ^child_station,
                  asked_to_kind: :station,
                  asked_to_id: ^station,
                  asked_to_work_item_id: ^root
                }
              ], _work_order} = act(ctx.work_order, :ask, ask_params(child, :customer))
    end

    test "lets the runner of a parent ask the supplier of its child", ctx do
      {child, root, station, child_station} =
        {ctx.child, ctx.root, ctx.station_id, ctx.child_station}

      assert {:ok,
              [
                %AskAsked{
                  work_item_id: ^child,
                  asking_work_item_id: ^root,
                  asking_station_id: ^station,
                  asked_to_kind: :station,
                  asked_to_id: ^child_station,
                  asked_to_work_item_id: ^child
                }
              ], _work_order} = act(ctx.work_order, :ask, ask_params(child, :supplier))
    end

    test "asks the customer only while the Work Item is open and not paused", ctx do
      for state <- [:in_handoff, :pushed_back, :in_work, :in_review] do
        work_order = put_state(ctx.work_order, ctx.child, state)
        assert {:ok, [%AskAsked{}], _} = act(work_order, :ask, ask_params(ctx.child, :customer))
      end

      for state <- [:paused, :accepted, :cancelled] do
        work_order = put_state(ctx.work_order, ctx.child, state)

        assert {:error, {:rule, message}} =
                 act(work_order, :ask, ask_params(ctx.child, :customer))

        assert message ==
                 "Work Item #{ctx.child} is #{state}. You can only ask while it is in_handoff or pushed_back or in_work or in_review."
      end
    end

    test "asks the supplier while the Work Item is open, paused included", ctx do
      for state <- [:in_handoff, :pushed_back, :in_work, :paused, :in_review] do
        work_order = put_state(ctx.work_order, ctx.child, state)
        assert {:ok, [%AskAsked{}], _} = act(work_order, :ask, ask_params(ctx.child, :supplier))
      end

      for state <- [:accepted, :cancelled] do
        work_order = put_state(ctx.work_order, ctx.child, state)

        assert {:error, {:rule, message}} =
                 act(work_order, :ask, ask_params(ctx.child, :supplier))

        assert message ==
                 "Work Item #{ctx.child} is #{state}. You can only ask while it is in_handoff or pushed_back or in_work or paused or in_review."
      end
    end

    test "is not found for a Work Item outside the Work Order", ctx do
      assert {:error, {:not_found, _}} =
               act(ctx.work_order, :ask, ask_params(Ids.new_work_item_id(), :customer))
    end
  end

  describe "ask/2 regarding an Ask" do
    setup ctx do
      {work_order, incoming} = add_ask(ctx.work_order, ctx.child, :supplier)
      %{work_order: work_order, incoming: incoming}
    end

    test "asks the customer about an open Ask addressed to the asker", ctx do
      incoming = ctx.incoming

      assert {:ok, [%AskAsked{regarding_id: ^incoming, asked_to_kind: :station}], _} =
               act(
                 ctx.work_order,
                 :ask,
                 ask_params(ctx.child, :customer, %{regarding_id: incoming})
               )
    end

    test "refuses an Ask that is not open, not addressed to the asker or unknown", ctx do
      answered = act!(ctx.work_order, :answer_ask, answer_params(ctx.incoming))
      {work_order, own} = add_ask(ctx.work_order, ctx.child, :customer)

      for {work_order, work_item_id, regarding_id} <- [
            {answered, ctx.child, ctx.incoming},
            {work_order, ctx.child, own},
            {ctx.work_order, ctx.root, ctx.incoming},
            {ctx.work_order, ctx.child, Ids.new_ask_id()}
          ] do
        params = ask_params(work_item_id, :customer, %{regarding_id: regarding_id})
        assert {:error, {:rule, message}} = act(work_order, :ask, params)

        assert message ==
                 "regarding_id must refer to an open Ask addressed to you when asking your customer"
      end
    end

    test "refuses regarding an Ask when asking the supplier", ctx do
      params = ask_params(ctx.child, :supplier, %{regarding_id: ctx.incoming})
      assert {:error, {:rule, "regarding_id must refer" <> _}} = act(ctx.work_order, :ask, params)
    end
  end

  describe "answer_ask/2" do
    test "answers an open Ask", ctx do
      {work_order, ask_id} = add_ask(ctx.work_order, ctx.root, :customer)
      user_id = Ecto.UUID.generate()
      {root, wo_id} = {ctx.root, work_order.id}
      answer = WorkTexts.text_id(wo_id, "The back door")

      assert {:ok,
              [
                %AskAnswered{
                  ask_id: ^ask_id,
                  work_order_id: ^wo_id,
                  work_item_id: ^root,
                  answer_text_id: ^answer,
                  answered_by_user_id: ^user_id
                }
              ], work_order} = act(work_order, :answer_ask, answer_params(ask_id, user_id))

      assert %Ask{state: :answered, answered_by_user_id: ^user_id} =
               work_order.asks[ask_id]
    end

    test "refuses an Ask that is answered or closed", ctx do
      {work_order, ask_id} = add_ask(ctx.work_order, ctx.root, :customer)
      answered = act!(work_order, :answer_ask, answer_params(ask_id))
      closed = put_in(work_order.asks[ask_id].state, :closed)

      for {work_order, state} <- [{answered, :answered}, {closed, :closed}] do
        assert {:error, {:rule, message}} =
                 act(work_order, :answer_ask, answer_params(ask_id))

        assert message == "Ask #{ask_id} is #{state}. You can only answer an open Ask."
      end
    end

    test "is not found for an Ask outside the Work Order", ctx do
      assert {:error, {:not_found, _}} =
               act(ctx.work_order, :answer_ask, answer_params(Ids.new_ask_id()))
    end
  end

  describe "closing Asks" do
    test "accepting a Work Item closes its open Asks in the same action", ctx do
      {work_order, first} = add_ask(ctx.work_order, ctx.child, :customer)
      {work_order, answered} = add_ask(work_order, ctx.child, :supplier)
      {work_order, second} = add_ask(work_order, ctx.child, :supplier)
      {work_order, on_root} = add_ask(work_order, ctx.root, :customer)
      work_order = act!(work_order, :answer_ask, answer_params(answered))
      work_order = put_state(work_order, ctx.child, :in_review)
      child = ctx.child

      assert {:ok,
              [
                %WorkItemAccepted{work_item_id: ^child},
                %AskClosed{ask_id: ^first, work_item_id: ^child, reason: :accepted},
                %AskClosed{ask_id: ^second, work_item_id: ^child, reason: :accepted}
              ], work_order} =
               act(work_order, :accept_work_item, %{work_item_id: child, accepted_by_user_id: nil})

      assert %{state: :closed, close_reason: :accepted} = work_order.asks[first]
      assert %{state: :answered} = work_order.asks[answered]
      assert %{state: :open} = work_order.asks[on_root]
    end

    test "cancelling closes the open Asks of every Work Item it cancels", ctx do
      {work_order, on_root} = add_ask(ctx.work_order, ctx.root, :customer)
      {work_order, on_child} = add_ask(work_order, ctx.child, :customer)
      {root, child} = {ctx.root, ctx.child}

      assert {:ok,
              [
                %WorkItemCancelled{work_item_id: ^root},
                %AskClosed{ask_id: ^on_root, work_item_id: ^root, reason: :cancelled},
                %WorkItemCancelled{work_item_id: ^child},
                %AskClosed{ask_id: ^on_child, work_item_id: ^child, reason: :cancelled}
              ], work_order} =
               act(work_order, :cancel_work_item, %{
                 work_item_id: root,
                 reason: nil,
                 cancelled_by_user_id: nil
               })

      assert %{state: :closed, close_reason: :cancelled} = work_order.asks[on_child]
    end

    test "leaves a Work Item with no open Asks with its own event only", ctx do
      assert {:ok, [%WorkItemCancelled{}], _} =
               act(ctx.work_order, :cancel_work_item, %{
                 work_item_id: ctx.child,
                 reason: nil,
                 cancelled_by_user_id: nil
               })
    end
  end
end
