defmodule Matara.Work.Evented.WorkItemsTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.{Evented, Views}
  alias Matara.Work.Evented.{RunnerWatch, Text}

  @runtime %Scope{kind: :runtime}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Reads"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, lead} =
      Revisions.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, packer} =
      Revisions.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "packer"
      })

    {:ok, work_order} =
      Evented.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "acceptance" => "Delivered",
        "budget_nano" => 100,
        "attachments" => [%{"label" => "map", "url" => "https://example.com/map"}]
      })

    root = to_string(work_order.root_work_item_id)
    supplier = %Scope{kind: :runner, subject_id: root, station_id: lead.id}

    child = fn title, budget ->
      {:ok, work_order} =
        Evented.create_child_work_item(supplier, root, %{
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
      packing_supplier: %Scope{kind: :runner, subject_id: packing, station_id: packer.id},
      wrapping: wrapping
    }
  end

  defp ids(%{data: data}), do: Enum.map(data, &to_string(&1.id))

  describe "get_work_item/2" do
    test "gives a person the Work Item with its texts and attachments", ctx do
      assert {:ok,
              %Views.WorkItem{
                title: "Delivery",
                request_text: %Text{body: "Deliver"},
                acceptance_text: %Text{body: "Delivered"},
                attachments: [%Views.WorkItemAttachment{label: "map", kind: "input"}],
                allocation: nil
              }} = Evented.get_work_item(ctx.member, ctx.root)
    end

    test "gives a runner its own Work Item with the allocation of its budget", ctx do
      {:ok, _} = Evented.report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 15})
      {:ok, _} = Evented.report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 5})

      assert {:ok, %Views.WorkItem{allocation: allocation}} =
               Evented.get_work_item(ctx.supplier, ctx.root)

      assert allocation == %{
               budget_nano: 100,
               spent_nano: 20,
               held_nano: 45,
               unallocated_nano: 35
             }
    end

    test "leaves out what an ended child held", ctx do
      {:ok, _} = Evented.cancel_work_item(ctx.supplier, ctx.wrapping, %{"reason" => "No"})

      assert {:ok, %{allocation: %{held_nano: 40, unallocated_nano: 60}}} =
               Evented.get_work_item(ctx.supplier, ctx.root)
    end

    test "a child that spent more than its budget holds nothing", ctx do
      {:ok, _} = Evented.report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 50})

      assert {:ok, %{allocation: %{spent_nano: 50, held_nano: 20, unallocated_nano: 30}}} =
               Evented.get_work_item(ctx.supplier, ctx.root)
    end

    test "a runner reads no other Work Item, and a runtime none", ctx do
      assert {:error, :not_found} = Evented.get_work_item(ctx.supplier, ctx.packing)
      assert {:error, :not_found} = Evented.get_work_item(@runtime, ctx.root)
      assert {:error, :not_found} = Evented.get_work_item(ctx.member, "nope")
    end
  end

  describe "list_work_items/3" do
    test "lists the Work Items of a Work Order with when they were created and changed state",
         ctx do
      assert {:ok, page} = Evented.list_work_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.root, ctx.packing, ctx.wrapping]

      [root | _] = page.data
      assert %DateTime{} = root.created_at
      assert root.state_changed_at == root.created_at

      {:ok, _} = Evented.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})
      {:ok, %{data: [root | _]}} = Evented.list_work_items(ctx.member, ctx.work_order_id, %{})
      assert DateTime.compare(root.state_changed_at, root.created_at) == :gt

      {:ok, _} = Evented.change_budget(ctx.member, ctx.root, %{"delta_nano" => 10})

      {:ok, %{data: [after_budget | _]}} =
        Evented.list_work_items(ctx.member, ctx.work_order_id, %{})

      assert after_budget.state_changed_at == root.state_changed_at
    end

    test "pages after a cursor", ctx do
      assert {:ok, %{next_after: cursor} = page} =
               Evented.list_work_items(ctx.member, ctx.work_order_id, %{"limit" => 2})

      assert ids(page) == [ctx.root, ctx.packing]

      assert {:ok, page} =
               Evented.list_work_items(ctx.member, ctx.work_order_id, %{"after" => cursor})

      assert ids(page) == [ctx.wrapping]
    end

    test "lists for a runner only its own Work Item, and nothing for a runtime", ctx do
      assert {:ok, page} = Evented.list_work_items(ctx.packing_supplier, ctx.work_order_id, %{})
      assert ids(page) == [ctx.packing]
      assert {:error, :not_found} = Evented.list_work_items(@runtime, ctx.work_order_id, %{})
    end
  end

  describe "list_children/3" do
    test "lists the children of a Work Item", ctx do
      assert {:ok, page} = Evented.list_children(ctx.member, ctx.root, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert {:ok, page} = Evented.list_children(ctx.supplier, ctx.root, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert {:ok, %{data: []}} = Evented.list_children(ctx.member, ctx.packing, %{})
    end

    test "lists for a runner only the children of its own Work Item", ctx do
      assert {:error, :not_found} = Evented.list_children(ctx.packing_supplier, ctx.root, %{})
      assert {:error, :not_found} = Evented.list_children(@runtime, ctx.root, %{})
    end
  end

  describe "get_budget/2" do
    test "gives the allocation and each child with its supplier", ctx do
      {:ok, _} = Evented.report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 15})

      {:ok, _} =
        Evented.commit_work_item(ctx.packing_supplier, ctx.packing, %{"understanding" => "Ok"})

      assert {:ok, %{allocation: allocation, children: [packing, wrapping]}} =
               Evented.get_budget(ctx.supplier, ctx.root)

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

    test "is read by a person, and by a runner only for its own Work Item", ctx do
      assert {:ok, %{children: [_, _]}} = Evented.get_budget(ctx.member, ctx.root)
      assert {:error, :not_found} = Evented.get_budget(ctx.packing_supplier, ctx.root)
      assert {:error, :not_found} = Evented.get_budget(@runtime, ctx.root)
    end
  end

  describe "work_item_titles/3 and count_work_items/2" do
    test "give the titles of the Work Items asked for", ctx do
      assert {:ok, titles} =
               Evented.work_item_titles(ctx.member, ctx.work_order_id, [
                 ctx.root,
                 ctx.wrapping,
                 "nope"
               ])

      assert titles == %{ctx.root => "Delivery", ctx.wrapping => "Wrapping"}

      assert {:ok, %{}} =
               Evented.work_item_titles(ctx.packing_supplier, ctx.work_order_id, [ctx.root])
    end

    test "count the Work Items per Station, state and whether held", ctx do
      for crashes <- 1..3 do
        {:ok, _} =
          Evented.report_actual(@runtime, ctx.packing, %{
            "value" => "crashed",
            "crashes" => crashes,
            "run" => 0
          })
      end

      assert {:ok, counts} = Evented.count_work_items(ctx.member, ctx.work_order_id)

      assert Enum.sort_by(counts, &{&1.station_id == ctx.packer.id, &1.held}) == [
               %{station_id: ctx.supplier.station_id, state: "in_handoff", held: false, count: 1},
               %{station_id: ctx.packer.id, state: "in_handoff", held: false, count: 1},
               %{station_id: ctx.packer.id, state: "in_handoff", held: true, count: 1}
             ]

      assert {:error, :not_found} = Evented.count_work_items(@runtime, ctx.work_order_id)
    end
  end

  describe "list_troubled_work_items/3" do
    test "lists open Work Items whose runner is held, crashed, waiting or not responding",
         ctx do
      {:ok, _} =
        Evented.report_actual(@runtime, ctx.packing, %{
          "value" => "crashed",
          "crashes" => 1,
          "run" => 0
        })

      {:ok, _} = Evented.report_actual(@runtime, ctx.root, %{"value" => "running", "run" => 0})

      {:ok, _} =
        Evented.report_actual(@runtime, ctx.wrapping, %{
          "value" => "waiting",
          "waiting_for" => "image",
          "run" => 0
        })

      assert {:ok, page} = Evented.list_troubled_work_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert [%{title: "Packing", runner: %{held: nil, actual: %{"value" => "crashed"}}} | _] =
               page.data

      {:ok, _} = Evented.cancel_work_item(ctx.supplier, ctx.wrapping, %{"reason" => "No"})
      assert {:ok, page} = Evented.list_troubled_work_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.packing]
    end

    test "lists a runner found not responding", ctx do
      {:ok, _} = Evented.report_actual(@runtime, ctx.root, %{"value" => "running", "run" => 0})

      {:ok, since, 0} =
        DateTime.from_iso8601(Repo.get(Views.WorkItemRunner, ctx.root).actual["since"])

      :ok = RunnerWatch.sweep(DateTime.add(since, 61, :second), 60_000)

      assert {:ok, %{data: [%{runner: %{silences: 1}}]}} =
               Evented.list_troubled_work_items(ctx.member, ctx.work_order_id, %{})
    end

    test "lists for a runner only its own Work Item", ctx do
      {:ok, _} =
        Evented.report_actual(@runtime, ctx.packing, %{
          "value" => "crashed",
          "crashes" => 1,
          "run" => 0
        })

      assert {:ok, %{data: []}} =
               Evented.list_troubled_work_items(ctx.supplier, ctx.work_order_id, %{})

      assert {:error, :not_found} =
               Evented.list_troubled_work_items(@runtime, ctx.work_order_id, %{})
    end
  end
end
