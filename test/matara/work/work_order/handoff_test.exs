defmodule Matara.Work.WorkOrder.HandoffTest do
  use ExUnit.Case, async: true

  alias Matara.Access.Scope
  alias Matara.Work.Ids
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.WorkItem

  alias Matara.Work.Events.{
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemCommitted,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned
  }

  setup do
    station_id = Ecto.UUID.generate()
    root = Ids.new_work_item_id()

    {:ok, events} =
      WorkOrder.submit_work_order(
        %WorkOrder{},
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
          work_order_id: Ids.new_work_order_id(),
          root_work_item_id: root,
          submitted_by_user_id: Ecto.UUID.generate()
        },
        []
      )

    %{
      work_order: rebuild(%WorkOrder{}, events),
      root: root,
      supplier: %Scope{kind: :runner, subject_id: to_string(root), station_id: station_id},
      customer: %Scope{kind: :person, role: :member, subject_id: Ecto.UUID.generate()}
    }
  end

  defp rebuild(work_order, events),
    do: Enum.reduce(events, work_order, &WorkOrder.apply_event(&2, &1))

  defp act(work_order, action, params, actor) do
    with {:ok, events} <- apply(WorkOrder, action, [work_order, params, [actor: actor]]),
         do: {:ok, events, rebuild(work_order, events)}
  end

  defp act!(work_order, action, params, actor) do
    {:ok, _events, work_order} = act(work_order, action, params, actor)
    work_order
  end

  defp commit(ctx, work_order \\ nil),
    do: act!(work_order || ctx.work_order, :commit_work_item, commit_params(ctx), ctx.supplier)

  defp push_back(ctx, work_order, rounds \\ 5) do
    act!(work_order, :push_back_work_item, push_back_params(ctx, rounds), ctx.supplier)
  end

  defp return(ctx, work_order),
    do: act!(work_order, :return_work_item, return_params(ctx), ctx.supplier)

  defp commit_params(ctx), do: %{work_item_id: ctx.root, understanding: "I will deliver"}

  defp push_back_params(ctx, rounds),
    do: %{work_item_id: ctx.root, reasons: "Which address?", handoff_rounds: rounds}

  defp amend_params(ctx, edits \\ %{}),
    do:
      Map.merge(
        %{work_item_id: ctx.root, reply: "Home", title: nil, request: nil, acceptance: nil},
        edits
      )

  defp return_params(ctx), do: %{work_item_id: ctx.root, result: "Delivered at home"}
  defp reject_params(ctx), do: %{work_item_id: ctx.root, reason: "It is at the neighbour's"}
  defp put_item(work_order, item), do: put_in(work_order.work_items[item.id], item)
  defp item(work_order, ctx), do: work_order.work_items[ctx.root]

  test "the root Work Item starts in handoff on its first attempt", ctx do
    root = ctx.root

    assert %WorkItem{id: ^root, state: :in_handoff, attempt: 1, push_back_count: 0} =
             item(ctx.work_order, ctx)
  end

  describe "commit_work_item/3" do
    test "commits the Work Item during handoff", ctx do
      root = ctx.root

      assert {:ok, [%WorkItemCommitted{work_item_id: ^root, understanding: "I will deliver"}],
              work_order} =
               act(ctx.work_order, :commit_work_item, commit_params(ctx), ctx.supplier)

      assert %WorkItem{state: :in_work, commitment: "I will deliver"} = item(work_order, ctx)
    end

    test "lets only the supplier commit", ctx do
      others = [
        ctx.customer,
        %{ctx.supplier | station_id: Ecto.UUID.generate()},
        %{ctx.supplier | subject_id: to_string(Ids.new_work_item_id())},
        %Scope{kind: :runtime},
        nil
      ]

      for actor <- others do
        assert {:error, {:forbidden, message}} =
                 act(ctx.work_order, :commit_work_item, commit_params(ctx), actor)

        assert message == "Only the supplier of Work Item #{ctx.root} can commit it."
      end
    end

    test "is refused outside handoff", ctx do
      work_order = commit(ctx)

      assert {:error, {:rule, message}} =
               act(work_order, :commit_work_item, commit_params(ctx), ctx.supplier)

      assert message ==
               "You can only commit on Work Item #{ctx.root} during handoff, and it is currently in_work."
    end

    test "is refused for a Work Item that is not in the Work Order", ctx do
      id = Ids.new_work_item_id()

      assert {:error, {:not_found, message}} =
               act(
                 ctx.work_order,
                 :commit_work_item,
                 %{commit_params(ctx) | work_item_id: id},
                 ctx.supplier
               )

      assert message == "Work Item #{id} is not in this Work Order"
    end
  end

  describe "push_back_work_item/3" do
    test "pushes back and counts the round", ctx do
      assert {:ok, [%WorkItemPushedBack{reasons: "Which address?", round: 1, rounds: 2}],
              work_order} =
               act(ctx.work_order, :push_back_work_item, push_back_params(ctx, 2), ctx.supplier)

      assert %WorkItem{state: :pushed_back, push_back_count: 1} = item(work_order, ctx)
    end

    test "waits for the customer's reply before the supplier acts again", ctx do
      work_order = push_back(ctx, ctx.work_order)

      waiting =
        "Your push back on Work Item #{ctx.root} is still waiting for your customer's reply."

      assert {:error, {:rule, ^waiting <> _}} =
               act(work_order, :push_back_work_item, push_back_params(ctx, 5), ctx.supplier)

      assert {:error, {:rule, ^waiting <> _}} =
               act(work_order, :commit_work_item, commit_params(ctx), ctx.supplier)
    end

    test "is refused once every round is used", ctx do
      work_order =
        ctx.work_order
        |> then(&push_back(ctx, &1, 1))
        |> act!(:amend_work_item, amend_params(ctx), ctx.customer)

      assert {:error, {:rule, message}} =
               act(work_order, :push_back_work_item, push_back_params(ctx, 1), ctx.supplier)

      assert message ==
               "You have used all 1 rounds of push back on Work Item #{ctx.root}. Disagree and commit with commit_work_item."

      assert {:ok, _events, _work_order} =
               act(work_order, :commit_work_item, commit_params(ctx), ctx.supplier)
    end

    test "lets only the supplier push back", ctx do
      assert {:error, {:forbidden, _message}} =
               act(ctx.work_order, :push_back_work_item, push_back_params(ctx, 5), ctx.customer)
    end
  end

  describe "amend_work_item/3" do
    test "answers a push back with the changes that differ and keeps the rounds", ctx do
      work_order = push_back(ctx, ctx.work_order)
      edits = %{title: "Delivery home", request: "Prepare the delivery", acceptance: ""}
      user_id = ctx.customer.subject_id

      assert {:ok,
              [
                %WorkItemAmended{
                  reply: "Home",
                  title: "Delivery home",
                  request: nil,
                  acceptance: "",
                  rounds_reset: false,
                  amended_by_user_id: ^user_id
                }
              ], work_order} =
               act(work_order, :amend_work_item, amend_params(ctx, edits), ctx.customer)

      assert %WorkItem{
               state: :in_handoff,
               title: "Delivery home",
               request: "Prepare the delivery",
               acceptance: "",
               push_back_count: 1
             } = item(work_order, ctx)
    end

    test "sends work in progress back to handoff and resets the rounds", ctx do
      work_order =
        ctx.work_order
        |> then(&push_back(ctx, &1))
        |> act!(:amend_work_item, amend_params(ctx), ctx.customer)

      work_order = commit(ctx, work_order)

      assert {:ok, [%WorkItemAmended{rounds_reset: true}], work_order} =
               act(work_order, :amend_work_item, amend_params(ctx), ctx.customer)

      assert %WorkItem{state: :in_handoff, push_back_count: 0, commitment: nil} =
               item(work_order, ctx)
    end

    test "is refused in handoff, in review and once accepted", ctx do
      assert {:error, {:rule, message}} =
               act(ctx.work_order, :amend_work_item, amend_params(ctx), ctx.customer)

      assert message =~ "is in handoff and has no push back waiting for your reply"

      in_review = return(ctx, commit(ctx))

      assert {:error, {:rule, message}} =
               act(in_review, :amend_work_item, amend_params(ctx), ctx.customer)

      assert message ==
               "Work Item #{ctx.root} has returned its result. Use accept(item_id) or reject(item_id, reason)."

      accepted = act!(in_review, :accept_work_item, %{work_item_id: ctx.root}, ctx.customer)

      assert {:error, {:rule, message}} =
               act(accepted, :amend_work_item, amend_params(ctx), ctx.customer)

      assert message == "Work Item #{ctx.root} can no longer be amended because it is accepted."
    end

    test "lets only the customer amend", ctx do
      work_order = push_back(ctx, ctx.work_order)

      for actor <- [ctx.supplier, %{ctx.customer | role: :viewer}, %Scope{kind: :runtime}] do
        assert {:error, {:forbidden, message}} =
                 act(work_order, :amend_work_item, amend_params(ctx), actor)

        assert message == "Only the customer of Work Item #{ctx.root} can amend it."
      end
    end
  end

  describe "return_work_item/3" do
    test "returns the result of the current attempt for review", ctx do
      assert {:ok, [%WorkItemReturned{result: "Delivered at home", attempt: 1}], work_order} =
               act(commit(ctx), :return_work_item, return_params(ctx), ctx.supplier)

      assert %WorkItem{state: :in_review, result: "Delivered at home", returned_attempt: 1} =
               item(work_order, ctx)
    end

    test "is refused unless the Work Item is in work", ctx do
      assert {:error, {:rule, message}} =
               act(ctx.work_order, :return_work_item, return_params(ctx), ctx.supplier)

      assert message ==
               "Work Item #{ctx.root} is in_handoff. You can only return_result while it is in_work."
    end

    test "lets only the supplier return", ctx do
      assert {:error, {:forbidden, _message}} =
               act(commit(ctx), :return_work_item, return_params(ctx), ctx.customer)
    end
  end

  describe "accept_work_item/3" do
    test "accepts the returned result", ctx do
      user_id = ctx.customer.subject_id

      assert {:ok, [%WorkItemAccepted{attempt: 1, accepted_by_user_id: ^user_id}], work_order} =
               act(
                 return(ctx, commit(ctx)),
                 :accept_work_item,
                 %{work_item_id: ctx.root},
                 ctx.customer
               )

      assert %WorkItem{state: :accepted} = item(work_order, ctx)
    end

    test "is refused unless the Work Item is in review", ctx do
      assert {:error, {:rule, message}} =
               act(commit(ctx), :accept_work_item, %{work_item_id: ctx.root}, ctx.customer)

      assert message ==
               "Work Item #{ctx.root} is in_work. You can only accept while it is in_review."
    end

    test "lets only the customer accept", ctx do
      assert {:error, {:forbidden, _message}} =
               act(
                 return(ctx, commit(ctx)),
                 :accept_work_item,
                 %{work_item_id: ctx.root},
                 ctx.supplier
               )
    end
  end

  describe "reject_work_item/3" do
    test "rejects the attempt and starts the next one", ctx do
      assert {:ok, [%WorkItemRejected{reason: "It is at the neighbour's", attempt: 1}],
              work_order} =
               act(return(ctx, commit(ctx)), :reject_work_item, reject_params(ctx), ctx.customer)

      assert %WorkItem{state: :in_work, attempt: 2} = item(work_order, ctx)

      assert {:ok, [%WorkItemReturned{attempt: 2}], work_order} =
               act(work_order, :return_work_item, return_params(ctx), ctx.supplier)

      assert %WorkItem{state: :in_review, returned_attempt: 2} = item(work_order, ctx)
    end

    test "is refused unless the Work Item is in review", ctx do
      assert {:error, {:rule, message}} =
               act(ctx.work_order, :reject_work_item, reject_params(ctx), ctx.customer)

      assert message ==
               "Work Item #{ctx.root} is in_handoff. You can only reject while it is in_review."
    end

    test "lets only the customer reject", ctx do
      assert {:error, {:forbidden, message}} =
               act(return(ctx, commit(ctx)), :reject_work_item, reject_params(ctx), ctx.supplier)

      assert message == "Only the customer of Work Item #{ctx.root} can reject it."
    end
  end

  describe "a child Work Item" do
    setup ctx do
      child = %WorkItem{
        id: Ids.new_work_item_id(),
        work_order_id: ctx.work_order.id,
        parent_id: ctx.root,
        station_id: Ecto.UUID.generate(),
        customer_station_id: ctx.supplier.station_id,
        state: :in_review
      }

      %{
        child: child,
        work_order: put_item(ctx.work_order, child),
        child_supplier: %Scope{
          kind: :runner,
          subject_id: to_string(child.id),
          station_id: child.station_id
        }
      }
    end

    test "has the runner of its parent as its customer", ctx do
      params = %{work_item_id: ctx.child.id}

      assert {:ok, [%WorkItemAccepted{accepted_by_user_id: nil}], _work_order} =
               act(ctx.work_order, :accept_work_item, params, ctx.supplier)

      for actor <- [
            ctx.customer,
            ctx.child_supplier,
            %{ctx.supplier | station_id: Ecto.UUID.generate()}
          ] do
        assert {:error, {:forbidden, _message}} =
                 act(ctx.work_order, :accept_work_item, params, actor)
      end
    end

    test "has its own runner as its supplier", ctx do
      work_order = put_item(ctx.work_order, %{ctx.child | state: :in_handoff})
      params = %{work_item_id: ctx.child.id, understanding: "On it"}

      assert {:ok, [%WorkItemCommitted{}], _work_order} =
               act(work_order, :commit_work_item, params, ctx.child_supplier)

      assert {:error, {:forbidden, _message}} =
               act(work_order, :commit_work_item, params, ctx.supplier)
    end
  end
end
