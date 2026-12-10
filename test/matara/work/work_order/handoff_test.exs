defmodule Matara.Work.WorkOrder.HandoffTest do
  use ExUnit.Case, async: true

  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemReturned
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

  defp commit(ctx, work_order \\ nil),
    do: act!(work_order || ctx.work_order, :commit_work_item, commit_params(ctx))

  defp push_back(ctx, work_order, rounds \\ 5),
    do: act!(work_order, :push_back_work_item, push_back_params(ctx, rounds))

  defp return(ctx, work_order), do: act!(work_order, :return_work_item, return_params(ctx))

  defp commit_params(ctx), do: %{work_item_id: ctx.root, understanding: "I will deliver"}

  defp push_back_params(ctx, rounds),
    do: %{work_item_id: ctx.root, reasons: "Which address?", handoff_rounds: rounds}

  defp amend_params(ctx, edits \\ %{}),
    do:
      Map.merge(
        %{
          work_item_id: ctx.root,
          reply: "Home",
          title: nil,
          request: nil,
          acceptance: nil,
          amended_by_user_id: ctx.user_id
        },
        edits
      )

  defp return_params(ctx), do: %{work_item_id: ctx.root, result: "Delivered at home"}
  defp accept_params(ctx), do: %{work_item_id: ctx.root, accepted_by_user_id: ctx.user_id}

  defp reject_params(ctx),
    do: %{
      work_item_id: ctx.root,
      reason: "It is at the neighbour's",
      rejected_by_user_id: ctx.user_id
    }

  defp item(work_order, ctx), do: work_order.work_items[ctx.root]

  defp text_id(ctx, body), do: WorkTexts.text_id(ctx.work_order.id, body)

  test "the root Work Item starts in handoff on its first attempt", ctx do
    root = ctx.root

    assert %WorkItem{id: ^root, state: :in_handoff, attempt: 1, push_back_count: 0} =
             item(ctx.work_order, ctx)
  end

  describe "commit_work_item/2" do
    test "commits the Work Item during handoff", ctx do
      root = ctx.root
      understanding = text_id(ctx, "I will deliver")

      assert {:ok,
              [%WorkItemCommitted{work_item_id: ^root, understanding_text_id: ^understanding}],
              work_order} =
               act(ctx.work_order, :commit_work_item, commit_params(ctx))

      assert %WorkItem{state: :in_work} = item(work_order, ctx)
    end

    test "is refused outside handoff", ctx do
      work_order = commit(ctx)

      assert {:error, {:rule, message}} =
               act(work_order, :commit_work_item, commit_params(ctx))

      assert message ==
               "You can only commit on Work Item #{ctx.root} during handoff, and it is currently in_work."
    end

    test "is refused for a Work Item that is not in the Work Order", ctx do
      id = Ids.new_work_item_id()

      assert {:error, {:not_found, message}} =
               act(
                 ctx.work_order,
                 :commit_work_item,
                 %{commit_params(ctx) | work_item_id: id}
               )

      assert message == "Work Item #{id} is not in this Work Order"
    end
  end

  describe "push_back_work_item/2" do
    test "pushes back and counts the round", ctx do
      reasons = text_id(ctx, "Which address?")

      assert {:ok, [%WorkItemPushedBack{reasons_text_id: ^reasons, round: 1, rounds: 2}],
              work_order} =
               act(ctx.work_order, :push_back_work_item, push_back_params(ctx, 2))

      assert %WorkItem{state: :pushed_back, push_back_count: 1} = item(work_order, ctx)
    end

    test "waits for the customer's reply before the supplier acts again", ctx do
      work_order = push_back(ctx, ctx.work_order)

      waiting =
        "Your push back on Work Item #{ctx.root} is still waiting for your customer's reply."

      assert {:error, {:rule, ^waiting <> _}} =
               act(work_order, :push_back_work_item, push_back_params(ctx, 5))

      assert {:error, {:rule, ^waiting <> _}} =
               act(work_order, :commit_work_item, commit_params(ctx))
    end

    test "is refused once every round is used", ctx do
      work_order =
        ctx.work_order
        |> then(&push_back(ctx, &1, 1))
        |> act!(:amend_work_item, amend_params(ctx))

      assert {:error, {:rule, message}} =
               act(work_order, :push_back_work_item, push_back_params(ctx, 1))

      assert message ==
               "You have used all 1 rounds of push back on Work Item #{ctx.root}. Disagree and commit with commit_work_item."

      assert {:ok, _events, _work_order} =
               act(work_order, :commit_work_item, commit_params(ctx))
    end
  end

  describe "amend_work_item/2" do
    test "answers a push back with the changes that differ and keeps the rounds", ctx do
      work_order = push_back(ctx, ctx.work_order)
      edits = %{title: "Delivery home", request: "Prepare the delivery", acceptance: ""}
      user_id = ctx.user_id

      [reply, request, acceptance] =
        Enum.map(["Home", "Prepare the delivery", ""], &text_id(ctx, &1))

      assert {:ok,
              [
                %WorkItemAmended{
                  reply_text_id: ^reply,
                  title: "Delivery home",
                  request_text_id: nil,
                  acceptance_text_id: ^acceptance,
                  rounds_reset: false,
                  amended_by_user_id: ^user_id
                }
              ], work_order} =
               act(work_order, :amend_work_item, amend_params(ctx, edits))

      assert %WorkItem{
               state: :in_handoff,
               title: "Delivery home",
               request_text_id: ^request,
               acceptance_text_id: ^acceptance,
               push_back_count: 1
             } = item(work_order, ctx)
    end

    test "sends work in progress back to handoff and resets the rounds", ctx do
      work_order =
        ctx.work_order
        |> then(&push_back(ctx, &1))
        |> act!(:amend_work_item, amend_params(ctx))

      work_order = commit(ctx, work_order)

      assert {:ok, [%WorkItemAmended{rounds_reset: true}], work_order} =
               act(work_order, :amend_work_item, amend_params(ctx))

      assert %WorkItem{state: :in_handoff, push_back_count: 0} =
               item(work_order, ctx)
    end

    test "is refused in handoff, in review and once accepted", ctx do
      assert {:error, {:rule, message}} =
               act(ctx.work_order, :amend_work_item, amend_params(ctx))

      assert message =~ "is in handoff and has no push back waiting for your reply"

      in_review = return(ctx, commit(ctx))

      assert {:error, {:rule, message}} =
               act(in_review, :amend_work_item, amend_params(ctx))

      assert message ==
               "Work Item #{ctx.root} has returned its result. Use accept(item_id) or reject(item_id, reason)."

      accepted = act!(in_review, :accept_work_item, accept_params(ctx))

      assert {:error, {:rule, message}} =
               act(accepted, :amend_work_item, amend_params(ctx))

      assert message == "Work Item #{ctx.root} can no longer be amended because it is accepted."
    end
  end

  describe "return_work_item/2" do
    test "returns the result of the current attempt for review", ctx do
      result = text_id(ctx, "Delivered at home")

      assert {:ok, [%WorkItemReturned{result_text_id: ^result, attempt: 1}], work_order} =
               act(commit(ctx), :return_work_item, return_params(ctx))

      assert %WorkItem{state: :in_review, returned_attempt: 1} =
               item(work_order, ctx)
    end

    test "is refused unless the Work Item is in work", ctx do
      assert {:error, {:rule, message}} =
               act(ctx.work_order, :return_work_item, return_params(ctx))

      assert message ==
               "Work Item #{ctx.root} is in_handoff. You can only return_result while it is in_work."
    end
  end

  describe "accept_work_item/2" do
    test "accepts the returned result", ctx do
      user_id = ctx.user_id

      assert {:ok, [%WorkItemAccepted{attempt: 1, accepted_by_user_id: ^user_id}], work_order} =
               act(
                 return(ctx, commit(ctx)),
                 :accept_work_item,
                 accept_params(ctx)
               )

      assert %WorkItem{state: :accepted} = item(work_order, ctx)
    end

    test "is refused unless the Work Item is in review", ctx do
      assert {:error, {:rule, message}} =
               act(commit(ctx), :accept_work_item, accept_params(ctx))

      assert message ==
               "Work Item #{ctx.root} is in_work. You can only accept while it is in_review."
    end
  end

  describe "reject_work_item/2" do
    test "rejects the attempt and starts the next one", ctx do
      reason = text_id(ctx, "It is at the neighbour's")

      assert {:ok, [%WorkItemRejected{reason_text_id: ^reason, attempt: 1}], work_order} =
               act(return(ctx, commit(ctx)), :reject_work_item, reject_params(ctx))

      assert %WorkItem{state: :in_work, attempt: 2} = item(work_order, ctx)

      assert {:ok, [%WorkItemReturned{attempt: 2}], work_order} =
               act(work_order, :return_work_item, return_params(ctx))

      assert %WorkItem{state: :in_review, returned_attempt: 2} = item(work_order, ctx)
    end

    test "is refused unless the Work Item is in review", ctx do
      assert {:error, {:rule, message}} =
               act(ctx.work_order, :reject_work_item, reject_params(ctx))

      assert message ==
               "Work Item #{ctx.root} is in_handoff. You can only reject while it is in_review."
    end
  end
end
