defmodule Matara.Work.WorkItemsTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.Watch
  alias Matara.Work
  alias Matara.Work.Projections
  alias Matara.Work.Text
  alias Matara.Work.Views
  alias Matara.WorkProjections

  @runtime %Scope{kind: :runtime}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Reads"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, lead} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, packer} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "packer"
      })

    {:ok, work_order} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "acceptance" => "Delivered",
        "budget_nano" => 100,
        "attachments" => [%{"label" => "map", "url" => "https://example.com/map"}]
      })

    root = to_string(work_order.root_work_item_id)
    supplier = worker_scope(root, lead.id)

    child = fn title, budget ->
      {:ok, work_order} =
        Work.create_child_work_item(supplier, root, %{
          "title" => title,
          "request" => "Pack it",
          "budget_nano" => budget,
          "supplier" => "packer"
        })

      [id | _] = Enum.reverse(work_order.work_items[work_order.root_work_item_id].child_ids)
      to_string(id)
    end

    packing = child.("Packing", 40)
    wrapping = child.("Wrapping", 20)

    %{
      owner: owner,
      member: member,
      work_order: work_order,
      work_order_id: to_string(work_order.id),
      root: root,
      packer: packer,
      supplier: supplier,
      packing: packing,
      packing_supplier: worker_scope(packing, packer.id),
      wrapping: wrapping
    }
  end

  defp ids(%{data: data}), do: Enum.map(data, &to_string(&1.id))

  describe "get_work_item/2" do
    test "gives a user the Work Item with its texts and attachments", ctx do
      assert %Views.WorkItem{
               title: "Delivery",
               request_text: %Text{body: "Deliver"},
               acceptance_text: %Text{body: "Delivered"},
               attachments: [%Views.WorkItemAttachment{label: "map", kind: "input"}],
               allocation: nil
             } = Work.get_work_item!(ctx.member, ctx.root)
    end

    test "gives a runner its own Work Item with the allocation of its budget", ctx do
      {:ok, _} = Work.report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 15})
      {:ok, _} = Work.report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 5})

      assert %Views.WorkItem{allocation: allocation} =
               Work.get_work_item!(ctx.supplier, ctx.root)

      assert allocation == %{
               budget_nano: 100,
               spent_nano: 20,
               held_nano: 45,
               unallocated_nano: 35
             }
    end

    test "leaves out what an ended child held", ctx do
      {:ok, _} = Work.cancel_work_item(ctx.supplier, ctx.wrapping, %{"reason" => "No"})

      assert %{allocation: %{held_nano: 40, unallocated_nano: 60}} =
               Work.get_work_item!(ctx.supplier, ctx.root)
    end

    test "a child that spent more than its budget holds nothing", ctx do
      {:ok, _} = Work.report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 50})

      assert %{allocation: %{spent_nano: 50, held_nano: 20, unallocated_nano: 30}} =
               Work.get_work_item!(ctx.supplier, ctx.root)
    end

    test "a runner finds no other Work Item, and a runtime finds none", ctx do
      for {scope, id} <- [
            {ctx.supplier, ctx.packing},
            {ctx.supplier, missing_work_item_id()},
            {@runtime, ctx.root},
            {ctx.member, "nope"}
          ] do
        assert_raise Ecto.NoResultsError, fn -> Work.get_work_item!(scope, id) end
      end

      assert {:error, {:forbidden, message}} = Work.get_budget(ctx.supplier, ctx.packing)

      assert message ==
               "Only a user or the Worker of Work Item #{ctx.packing} can read the budget of it."

      assert {:error, {:forbidden, _}} = Work.get_budget(@runtime, ctx.root)
    end
  end

  describe "list_work_items/3" do
    test "lists the Work Items of a Work Order with when they were created and changed state",
         ctx do
      assert {:ok, page} = Work.list_work_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.root, ctx.packing, ctx.wrapping]

      [root | _] = page.data
      assert %DateTime{} = root.created_at
      assert root.state_changed_at == root.created_at

      {:ok, _} = Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})
      {:ok, %{data: [root | _]}} = Work.list_work_items(ctx.member, ctx.work_order_id, %{})
      assert DateTime.after?(root.state_changed_at, root.created_at)

      {:ok, _} = Work.change_budget(ctx.member, ctx.root, %{"delta_nano" => 10})

      {:ok, %{data: [after_budget | _]}} =
        Work.list_work_items(ctx.member, ctx.work_order_id, %{})

      assert after_budget.state_changed_at == root.state_changed_at
    end

    test "pages after a cursor", ctx do
      assert {:ok, %{next_after: cursor} = page} =
               Work.list_work_items(ctx.member, ctx.work_order_id, %{"limit" => 2})

      assert ids(page) == [ctx.root, ctx.packing]

      assert {:ok, page} =
               Work.list_work_items(ctx.member, ctx.work_order_id, %{"after" => cursor})

      assert ids(page) == [ctx.wrapping]
    end

    test "lists for a runner only its own Work Item, and refuses a runtime", ctx do
      assert {:ok, page} = Work.list_work_items(ctx.packing_supplier, ctx.work_order_id, %{})
      assert ids(page) == [ctx.packing]
      assert {:error, {:forbidden, _}} = Work.list_work_items(@runtime, ctx.work_order_id, %{})
    end

    test "refuses a runner of another Work Order, and is not found for a missing one", ctx do
      stranger = stranger()

      assert {:error, {:forbidden, message}} =
               Work.list_work_items(stranger, ctx.work_order_id, %{})

      assert message ==
               "Only a user or the Worker of a Work Item of Work Order #{ctx.work_order_id} " <>
                 "can list the Work Items of it."

      assert {:error, :not_found} = Work.list_work_items(ctx.member, missing_work_order_id(), %{})
    end
  end

  describe "list_children/3" do
    test "lists the children of a Work Item", ctx do
      assert {:ok, page} = Work.list_children(ctx.member, ctx.root, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert {:ok, page} = Work.list_children(ctx.supplier, ctx.root, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert {:ok, %{data: []}} = Work.list_children(ctx.member, ctx.packing, %{})
    end

    test "lists for a runner only the children of its own Work Item", ctx do
      assert {:error, {:forbidden, message}} =
               Work.list_children(ctx.packing_supplier, ctx.root, %{})

      assert message ==
               "Only a user or the Worker of Work Item #{ctx.root} can list the children of it."

      assert {:error, :not_found} =
               Work.list_children(ctx.packing_supplier, missing_work_item_id(), %{})

      assert {:error, {:forbidden, _}} = Work.list_children(@runtime, ctx.root, %{})
    end
  end

  describe "get_budget/2" do
    test "gives the allocation and each child with its supplier", ctx do
      {:ok, _} = Work.report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 15})

      {:ok, _} =
        Work.commit_work_item(ctx.packing_supplier, ctx.packing, %{"understanding" => "Ok"})

      assert {:ok, %{allocation: allocation, children: [packing, wrapping]}} =
               Work.get_budget(ctx.supplier, ctx.root)

      assert allocation == %{
               budget_nano: 100,
               spent_nano: 15,
               held_nano: 45,
               unallocated_nano: 40
             }

      assert %{
               title: "Packing",
               budget_nano: 40,
               spent_nano: 15,
               state: "in_work",
               supplier: "packer"
             } = packing

      assert to_string(packing.id) == ctx.packing
      assert %{title: "Wrapping", state: "in_handoff", spent_nano: 0} = wrapping
    end

    test "is read by a user, and by a runner only for its own Work Item", ctx do
      assert {:ok, %{children: [_, _]}} = Work.get_budget(ctx.member, ctx.root)
      assert {:error, {:forbidden, message}} = Work.get_budget(ctx.packing_supplier, ctx.root)

      assert message ==
               "Only a user or the Worker of Work Item #{ctx.root} can read the budget of it."

      assert {:error, :not_found} = Work.get_budget(ctx.packing_supplier, missing_work_item_id())

      assert {:error, {:forbidden, _}} = Work.get_budget(@runtime, ctx.root)
    end
  end

  describe "list_troubled_work_items/3" do
    test "lists open Work Items with an open Blocker or whose Run crashed, waits or is not responding",
         ctx do
      {:ok, _} =
        Runtime.report_actual(@runtime, ctx.packing, %{
          "value" => "crashed",
          "crashes" => 1,
          "run" => 0
        })

      {:ok, _} = Runtime.report_actual(@runtime, ctx.root, %{"value" => "running", "run" => 0})

      {:ok, _} =
        Runtime.report_actual(@runtime, ctx.wrapping, %{
          "value" => "waiting",
          "waiting_for" => "image",
          "run" => 0
        })

      assert {:ok, page} = CrossContext.list_troubled_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert [%{title: "Packing", blockers: [], run: %{actual: %{"value" => "crashed"}}} | _] =
               page.data

      {:ok, blocker} = Work.raise_blocker(ctx.supplier, ctx.root, %{"reason" => "needs_access"})
      assert {:ok, page} = CrossContext.list_troubled_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.root, ctx.packing, ctx.wrapping]
      assert [%{blockers: [^blocker], run: %{not_responding_count: 0}} | _] = page.data
      {:ok, _} = Work.clear_blocker(ctx.member, ctx.root, to_string(blocker.id), %{})

      {:ok, _} = Work.cancel_work_item(ctx.supplier, ctx.wrapping, %{"reason" => "No"})
      assert {:ok, page} = CrossContext.list_troubled_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.packing]
    end

    test "lists a runner found not responding", ctx do
      projections = WorkProjections.start([Projections.Wanted])
      {:ok, _} = Runtime.report_actual(@runtime, ctx.root, %{"value" => "running", "run" => 0})
      WorkProjections.settle(projections)

      {:ok, since, 0} =
        DateTime.from_iso8601(Repo.get(Matara.Runtime.Views.CurrentRun, ctx.root).actual["since"])

      :ok = Watch.sweep(DateTime.shift(since, second: 61), 60_000)

      assert {:ok, %{data: [%{run: %{not_responding_count: 1}}]}} =
               CrossContext.list_troubled_items(ctx.member, ctx.work_order_id, %{})
    end

    test "lists for a runner only its own Work Item", ctx do
      {:ok, _} =
        Runtime.report_actual(@runtime, ctx.packing, %{
          "value" => "crashed",
          "crashes" => 1,
          "run" => 0
        })

      assert {:ok, %{data: []}} =
               CrossContext.list_troubled_items(ctx.supplier, ctx.work_order_id, %{})

      assert {:error, {:forbidden, _}} =
               CrossContext.list_troubled_items(@runtime, ctx.work_order_id, %{})
    end

    test "refuses a runner of another Work Order, and is not found for a missing one", ctx do
      stranger = stranger()

      assert {:error, {:forbidden, message}} =
               CrossContext.list_troubled_items(stranger, ctx.work_order_id, %{})

      assert message =~ "can list the troubled Work Items of it."

      assert {:error, :not_found} =
               CrossContext.list_troubled_items(ctx.member, missing_work_order_id(), %{})
    end
  end

  describe "commands" do
    test "refuse a runner of another Floor before its Revision is read", ctx do
      stranger = stranger()

      assert {:error, {:forbidden, message}} =
               Work.commit_work_item(stranger, ctx.root, %{"understanding" => "Mine"})

      assert message == "Only the Worker of Work Item #{ctx.root} can commit it."

      assert {:error, {:forbidden, _}} =
               Work.change_profile(stranger, ctx.packing, %{"profile" => "default"})

      assert {:error, {:forbidden, _}} =
               Work.create_child_work_item(stranger, ctx.root, %{
                 "title" => "Mine",
                 "request" => "Mine",
                 "budget_nano" => 1,
                 "supplier" => "packer"
               })

      assert {:error, :not_found} =
               Work.commit_work_item(ctx.supplier, missing_work_item_id(), %{
                 "understanding" => "Mine"
               })
    end
  end

  defp stranger,
    do: %Scope{
      kind: :runner,
      principal: %Principal{kind: "runner", id: "#{missing_work_item_id()}/1"}
    }
end
