defmodule Matara.Work.UseCases.WorkItemsTest do
  use Matara.DataCase, async: true

  import Matara.AttachmentsFixtures
  import Matara.CrossContext, only: [authenticate_token: 1]

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Access.Principal
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.AccountsFixtures
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Ids
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Runtime
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Projections
  alias Matara.Work.Text
  alias Matara.Work.UseCases.WorkItems
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder
  alias Matara.Work.WorkOrder.WorkItem
  alias Matara.WorkSubscribers

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Work items"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, station} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    attrs = %{
      "floor_id" => floor.id,
      "title" => "Delivery",
      "request" => "Prepare the delivery",
      "budget_nano" => 100
    }

    %{
      owner: owner,
      member: member,
      viewer: viewer,
      floor: floor,
      group: group,
      station: station,
      attrs: attrs
    }
  end

  defp user_id_scopes(_ctx) do
    %{
      root: %WorkItem{id: Ids.new_work_item_id(), station_id: Ecto.UUID.generate()},
      member: %Scope{kind: :user, role: :member, subject_id: Ecto.UUID.generate()},
      runner: %Scope{kind: :runner, principal: %Principal{kind: "runner", id: "wi_x/1"}}
    }
  end

  describe "user_id/1" do
    setup :user_id_scopes

    test "is the user's id, and nil for anyone else", ctx do
      assert WorkItems.user_id(ctx.member) == ctx.member.subject_id
      assert WorkItems.user_id(ctx.runner) == nil
    end
  end

  describe "handoff and review" do
    setup ctx do
      {:ok, submitted, _version} = submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id

      %{
        submitted: submitted,
        root: root,
        supplier: worker_scope(root)
      }
    end

    defp view(id),
      do:
        Views.WorkItem
        |> Repo.get!(id)
        |> Repo.preload([:request_text, :acceptance_text, :commitment_text, :result_text])

    test "takes the root Work Item from handoff through review to acceptance", ctx do
      root = ctx.root

      assert {:ok, _, _version} =
               push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      assert %{state: "pushed_back", push_back_count: 1} = view(root)

      assert {:ok, _, _version} =
               amend_work_item(ctx.owner, to_string(root), %{
                 "reply" => "Home",
                 "title" => "Delivery home"
               })

      assert %{state: "in_handoff", title: "Delivery home", push_back_count: 1} = view(root)

      assert {:ok, _, _version} =
               commit_work_item(ctx.supplier, root, %{"understanding" => "I will deliver"})

      assert {:ok, _, _version} = return_work_item(ctx.supplier, root, %{"result" => "Done"})
      assert %{state: "in_review", returned_attempt: 1} = view(root)

      assert {:ok, _, _version} =
               reject_work_item(ctx.member, root, %{"reason" => "Wrong door"})

      assert %{state: "in_work", attempt: 2} = view(root)

      assert {:ok, _, _version} =
               return_work_item(ctx.supplier, root, %{"result" => "Done again"})

      assert {:ok, %WorkOrder{} = work_order, _version} =
               accept_work_item(ctx.member, root, %{})

      assert %{state: :accepted, attempt: 2} = work_order.work_items[root]

      assert %{
               state: "accepted",
               attempt: 2,
               result_text: %Text{body: "Done again"},
               returned_attempt: 2,
               commitment_text: %Text{body: "I will deliver"}
             } = view(root)

      assert [
               %WorkOrderCreated{},
               %WorkOrderSubmitted{},
               %WorkItemCreated{},
               %WorkItemPushedBack{round: 1, rounds: 5},
               %WorkItemAmended{amended_by_user_id: amended_by},
               %WorkItemCommitted{},
               %WorkItemReturned{attempt: 1},
               %WorkItemRejected{attempt: 1, rejected_by_user_id: rejected_by},
               %WorkItemReturned{attempt: 2},
               %WorkItemAccepted{attempt: 2}
             ] = stored_events(work_order)

      assert {amended_by, rejected_by} == {ctx.owner.subject_id, ctx.member.subject_id}
      assert stored_work_order(work_order) == work_order
    end

    test "uses the push back rounds of the Work Order's Revision", ctx do
      Repo.update_all(
        from(revision in Revision, where: revision.id == ^ctx.floor.default_revision_id),
        set: [handoff_rounds: 1]
      )

      assert {:ok, _, _version} =
               push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "?"})

      assert {:ok, _, _version} = amend_work_item(ctx.member, ctx.root, %{"reply" => "Home"})

      assert {:error, {:rule, "You have used all 1 rounds of push back" <> _}} =
               push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "?"})
    end

    test "returns refusals without appending", ctx do
      assert {:error, {:forbidden, message}} =
               commit_work_item(ctx.member, ctx.root, %{"understanding" => "Me"})

      assert message == "Only the Worker of Work Item #{ctx.root} can commit it."

      assert {:error, {:rule, _message}} = accept_work_item(ctx.member, ctx.root, %{})
      assert length(stored_events(ctx.submitted)) == 3
      assert %{state: "in_handoff"} = view(ctx.root)
    end

    test "returns invalid input before reading the Work Order", ctx do
      assert {:error, %Ecto.Changeset{} = changeset} =
               reject_work_item(ctx.member, Ids.new_work_item_id(), %{"reason" => ""})

      assert %{reason: ["must say what the supplier should change"]} = errors_on(changeset)
    end

    test "is not found for an id that is not a Work Item", ctx do
      for id <- [Ids.new_work_item_id(), Ecto.UUID.generate()] do
        assert {:error, :not_found} =
                 commit_work_item(ctx.supplier, id, %{"understanding" => "Me"})
      end

      for id <- [ctx.submitted.id, "x"] do
        assert_raise CastError, fn ->
          commit_work_item(ctx.supplier, id, %{"understanding" => "Me"})
        end
      end
    end
  end

  describe "texts" do
    setup ctx do
      {:ok, submitted, _version} = submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id

      %{
        submitted: submitted,
        root: root,
        supplier: worker_scope(root)
      }
    end

    defp texts(work_order),
      do:
        Repo.all(
          from text in Text, where: text.work_order_id == ^work_order.id, select: text.body
        )

    defp raw_events(work_order) do
      {:ok, recorded} = EventStore.read(to_string(work_order.id))
      Enum.map(recorded, & &1.data)
    end

    test "keeps every text out of the events and writes it with them", ctx do
      root = ctx.root

      {:ok, _, _version} =
        push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      {:ok, _, _version} =
        amend_work_item(ctx.member, root, %{
          "reply" => "Home",
          "request" => "Prepare the delivery at home",
          "acceptance" => "At the door"
        })

      {:ok, _, _version} =
        commit_work_item(ctx.supplier, root, %{"understanding" => "I will"})

      {:ok, _} = post_ask(ctx.supplier, root, %{"text" => "Which door?"})
      {:ok, _, _version} = return_work_item(ctx.supplier, root, %{"result" => "Done"})
      {:ok, _, _version} = reject_work_item(ctx.member, root, %{"reason" => "Wrong door"})
      {:ok, _, _version} = cancel_work_item(ctx.member, root, %{"reason" => "Not needed"})

      bodies = [
        "Prepare the delivery",
        "Which address?",
        "Home",
        "Prepare the delivery at home",
        "At the door",
        "I will",
        "Which door?",
        "Done",
        "Wrong door",
        "Not needed"
      ]

      assert Enum.sort(texts(ctx.submitted)) == Enum.sort(bodies)

      stored = ctx.submitted |> raw_events() |> Jason.encode!()
      for body <- bodies, do: refute(stored =~ body)
    end

    test "points the view at the amended brief's new text and keeps the old one", ctx do
      root = ctx.root

      {:ok, _, _version} =
        push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      before = Repo.get!(Views.WorkItem, root).request_text_id

      {:ok, _, _version} =
        amend_work_item(ctx.member, root, %{
          "reply" => "Home",
          "request" => "Prepare the delivery at home"
        })

      assert %{root_work_item: item} = Work.get_work_order!(ctx.member, ctx.submitted.id)
      assert %{request_text: %Text{body: "Prepare the delivery at home"}} = item
      assert item.request_text_id != before
      assert %Text{body: "Prepare the delivery"} = Repo.get!(Text, before)
    end

    test "leaves an unchanged brief out of the amendment", ctx do
      root = ctx.root

      {:ok, _, _version} =
        push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      {:ok, _, _version} =
        amend_work_item(ctx.member, root, %{
          "reply" => "Keep it",
          "request" => "Prepare the delivery"
        })

      assert %WorkItemAmended{request_text_id: nil} = List.last(stored_events(ctx.submitted))
    end

    test "stores a text once in its Work Order", ctx do
      {:ok, _} = post_ask(ctx.supplier, ctx.root, %{"text" => "Which door?"})
      {:ok, _} = post_ask(ctx.supplier, ctx.root, %{"text" => "Which door?"})

      assert Enum.sort(texts(ctx.submitted)) == ["Prepare the delivery", "Which door?"]

      {:ok, other, _version} = submit_work_order(ctx.member, ctx.attrs)
      assert texts(other) == ["Prepare the delivery"]
    end

    test "writes no text for a refused command", ctx do
      {:ok, _, _version} =
        commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})

      assert {:error, {:rule, _}} =
               commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Again"})

      refute "Again" in texts(ctx.submitted)
    end

    test "never changes a text", ctx do
      assert_raise Postgrex.Error, ~r/work_texts is immutable/, fn ->
        Repo.update_all(from(text in Text, where: text.work_order_id == ^ctx.submitted.id),
          set: [body: "Changed"]
        )
      end
    end
  end

  describe "children and cancel" do
    setup ctx do
      {:ok, packer} =
        ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
          "group_id" => ctx.station.group_id,
          "name" => "packer"
        })

      {:ok, submitted, _version} = submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id

      %{
        packer: packer,
        submitted: submitted,
        root: root,
        supplier: worker_scope(root)
      }
    end

    defp child_attrs(target),
      do: Map.merge(%{"title" => "Packing", "request" => "Pack it", "budget_nano" => 40}, target)

    defp only_child(work_order, parent_id) do
      [child_id] = work_order.work_items[parent_id].child_ids
      work_order.work_items[child_id]
    end

    test "creates a child for a Station named or given by id, and shows it", ctx do
      assert {:ok, work_order, _version} =
               create_child_work_item(
                 ctx.supplier,
                 to_string(ctx.root),
                 child_attrs(%{"supplier" => "packer"})
               )

      child = only_child(work_order, ctx.root)
      assert child.station_id == ctx.packer.id

      assert %{
               parent_id: parent_id,
               station_id: station_id,
               customer_station_id: customer_station_id,
               state: "in_handoff",
               budget_nano: 40
             } = view(child.id)

      assert {parent_id, station_id, customer_station_id} ==
               {ctx.root, ctx.packer.id, ctx.station.id}

      assert {:ok, _, _version} =
               create_child_work_item(
                 ctx.supplier,
                 ctx.root,
                 child_attrs(%{"supplying_station_id" => ctx.packer.id})
               )

      assert [_, _, _, %WorkItemCreated{}, %WorkItemCreated{}] = stored_events(ctx.submitted)
    end

    test "refuses a Station the parent does not send to", ctx do
      assert {:error, {:rule, "supplier must name a Station you send to" <> _}} =
               create_child_work_item(
                 ctx.supplier,
                 ctx.root,
                 child_attrs(%{"supplier" => "lead"})
               )

      assert {:error, :not_found} =
               create_child_work_item(
                 ctx.supplier,
                 ctx.root,
                 child_attrs(%{"supplying_station_id" => Ecto.UUID.generate()})
               )

      assert length(stored_events(ctx.submitted)) == 3
    end

    test "takes a child through handoff and review with its parent's runner as customer", ctx do
      {:ok, work_order, _version} =
        create_child_work_item(
          ctx.supplier,
          ctx.root,
          child_attrs(%{"supplier" => "packer"})
        )

      child = only_child(work_order, ctx.root)
      child_supplier = worker_scope(child.id)

      assert {:ok, _, _version} =
               commit_work_item(child_supplier, child.id, %{"understanding" => "OK"})

      assert {:ok, _, _version} =
               return_work_item(child_supplier, child.id, %{"result" => "Packed"})

      assert {:error, {:forbidden, message}} = accept_work_item(ctx.member, child.id, %{})
      assert message == "Only the customer of Work Item #{child.id} can accept it."
      assert {:ok, _, _version} = accept_work_item(ctx.supplier, child.id, %{})
      assert %{state: "accepted"} = view(child.id)
    end

    test "cancels a Work Item and the open ones below it, and shows them cancelled", ctx do
      {:ok, work_order, _version} =
        create_child_work_item(
          ctx.supplier,
          ctx.root,
          child_attrs(%{"supplier" => "packer"})
        )

      child = only_child(work_order, ctx.root)

      assert {:error, {:forbidden, _}} =
               cancel_work_item(ctx.supplier, ctx.root, %{"reason" => "Stop"})

      assert {:ok, work_order, _version} =
               cancel_work_item(ctx.member, ctx.root, %{"reason" => "Not needed"})

      assert %{state: "cancelled"} = view(ctx.root)
      assert %{state: "cancelled"} = view(child.id)
      {root, child_id} = {ctx.root, child.id}

      assert [
               _,
               _,
               _,
               %WorkItemCreated{},
               %WorkItemCancelled{work_item_id: ^root, cancelled_with: ^root},
               %WorkItemCancelled{work_item_id: ^child_id, cancelled_with: ^root}
             ] = stored_events(work_order)

      assert stored_work_order(work_order) == work_order

      assert {:error, {:rule, "Work Item " <> _}} =
               cancel_work_item(ctx.member, ctx.root, %{})
    end
  end

  describe "spend and budget" do
    setup ctx do
      {:ok, _} =
        ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
          "group_id" => ctx.station.group_id,
          "name" => "packer"
        })

      {:ok, submitted, _version} = submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id
      supplier = worker_scope(root)

      {:ok, work_order, _version} =
        create_child_work_item(supplier, root, %{
          "title" => "Packing",
          "request" => "Pack it",
          "budget_nano" => 40,
          "supplier" => "packer"
        })

      [child] = work_order.work_items[root].child_ids

      %{
        submitted: submitted,
        root: root,
        child: child,
        supplier: supplier,
        packer: worker_scope(child)
      }
    end

    test "counts spend up the tree, pauses at the budget and resumes when it is raised", ctx do
      assert {:ok, _, _version} =
               commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      assert {:error, {:forbidden, _}} =
               report_spend(ctx.supplier, ctx.child, %{"amount_nano" => 5})

      assert {:ok, _, _version} =
               report_spend(ctx.packer, ctx.child, %{"amount_nano" => 40, "model" => "m"})

      assert %{state: "paused", spent_nano: 40, own_spend_nano: 40, budget_nano: 40} =
               view(ctx.child)

      assert %{state: "in_handoff", spent_nano: 40, own_spend_nano: 0} = view(ctx.root)

      assert {:error, {:rule, "A Station can only add budget to a child item."}} =
               change_budget(ctx.supplier, ctx.child, %{"delta_nano" => -1})

      assert {:error, {:forbidden, _}} =
               change_budget(ctx.packer, ctx.child, %{"delta_nano" => 1})

      assert {:ok, _, _version} =
               change_budget(ctx.supplier, ctx.child, %{"delta_nano" => 10})

      assert %{state: "in_work", budget_nano: 50} = view(ctx.child)

      assert {:ok, work_order, _version} =
               change_budget(ctx.member, ctx.root, %{"delta_nano" => -10})

      assert %{budget_nano: 90} = view(ctx.root)

      {child, member_id} = {ctx.child, ctx.member.subject_id}

      assert [
               _,
               _,
               _,
               %WorkItemCreated{},
               %WorkItemCommitted{},
               %WorkItemSpendReported{work_item_id: ^child, amount_nano: 40, model: "m"},
               %WorkItemPaused{work_item_id: ^child, spent_nano: 40, budget_nano: 40},
               %WorkItemBudgetChanged{delta_nano: 10, changed_by_user_id: nil},
               %WorkItemResumed{work_item_id: ^child},
               %WorkItemBudgetChanged{delta_nano: -10, changed_by_user_id: ^member_id}
             ] = stored_events(work_order)

      assert stored_work_order(work_order) == work_order
    end
  end

  defp reads_tree(_ctx) do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Reads"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, _} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    {:ok, packer} =
      ByID.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "packer"
      })

    {:ok, work_order, _version} =
      submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "acceptance" => "Delivered",
        "budget_nano" => 100,
        "attachments" => [%{"label" => "map", "url" => "https://example.com/map"}]
      })

    root = to_string(work_order.root_work_item_id)
    supplier = worker_scope(root)

    child = fn title, budget ->
      {:ok, work_order, _version} =
        create_child_work_item(supplier, root, %{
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
      packing_supplier: worker_scope(packing),
      wrapping: wrapping
    }
  end

  defp ids(%{data: data}), do: Enum.map(data, &to_string(&1.id))

  defp stranger,
    do: %Scope{
      kind: :runner,
      principal: %Principal{kind: "runner", id: to_string(missing_work_item_id())}
    }

  describe "get_work_item/2" do
    setup :reads_tree

    test "gives a user the Work Item with its texts and attachments", ctx do
      WorkSubscribers.run([Projections.Attachments.projection()])

      assert %Views.WorkItem{
               title: "Delivery",
               request_text: %Text{body: "Deliver"},
               acceptance_text: %Text{body: "Delivered"},
               attachments: [%Views.WorkItemAttachment{label: "map", kind: "input"}]
             } = Work.get_work_item!(ctx.member, ctx.root)
    end

    test "a runner finds no other Work Item than its own and its children", ctx do
      assert %{id: _} = Work.get_work_item!(ctx.supplier, ctx.packing)

      for {scope, id} <- [
            {ctx.packing_supplier, ctx.root},
            {ctx.supplier, missing_work_item_id()}
          ] do
        assert_raise Ecto.NoResultsError, fn -> Work.get_work_item!(scope, id) end
      end

      assert_raise CastError, fn -> Work.get_work_item!(ctx.member, "nope") end

      assert {:error, {:forbidden, message}} = Work.fetch_budget(ctx.supplier, ctx.packing)

      assert message ==
               "Only a user or the Worker of Work Item #{ctx.packing} can read the budget of it."
    end
  end

  describe "fetch_blocker/3" do
    setup :assigned_work_order

    test "its customer and Worker read a Blocker and others do not", ctx do
      {:ok, _, _version} =
        Work.raise_blocker(ctx.supplier, ctx.root, %{"reason" => "needs_access"})

      WorkSubscribers.run(ctx.subscribers)

      [%{id: id} = blocker] =
        Repo.all(Views.Blocker.open(where(Views.Blocker, work_item_id: ^ctx.root)))

      for scope <- [ctx.member, ctx.supplier],
          do: assert({:ok, ^blocker} = Work.fetch_blocker(scope, ctx.root, to_string(id)))

      assert {:error, :not_found} =
               Work.fetch_blocker(stranger_scope(ctx.root), ctx.root, to_string(id))

      assert {:error, :not_found} =
               Work.fetch_blocker(ctx.member, ctx.root, to_string(Work.new_blocker_id()))
    end
  end

  describe "list_work_items/3" do
    setup :reads_tree

    test "lists the Work Items of a Work Order with when they were created and changed state",
         ctx do
      assert {:ok, page} = Work.list_work_items(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.root, ctx.packing, ctx.wrapping]

      [root | _] = page.data
      assert %DateTime{} = root.created_at
      assert root.state_changed_at == root.created_at

      {:ok, _, _version} =
        commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})

      {:ok, %{data: [root | _]}} = Work.list_work_items(ctx.member, ctx.work_order_id, %{})
      assert DateTime.after?(root.state_changed_at, root.created_at)

      {:ok, _, _version} = change_budget(ctx.member, ctx.root, %{"delta_nano" => 10})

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

    test "refuses a runner, and is not found for a missing one", ctx do
      stranger = stranger()

      assert {:error, :not_found} = Work.list_work_items(stranger, ctx.work_order_id, %{})

      assert {:error, :not_found} = Work.list_work_items(ctx.member, missing_work_order_id(), %{})
    end
  end

  describe "list_children/3" do
    setup :reads_tree

    test "lists the children of a Work Item", ctx do
      assert {:ok, page} = Work.list_children(ctx.member, ctx.root, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert {:ok, page} = Work.list_children(ctx.supplier, ctx.root, %{})
      assert ids(page) == [ctx.packing, ctx.wrapping]

      assert {:ok, %{data: []}} = Work.list_children(ctx.member, ctx.packing, %{})
    end

    test "lists for a runner only the children of its own Work Item", ctx do
      assert {:error, :not_found} = Work.list_children(ctx.packing_supplier, ctx.root, %{})

      assert {:error, :not_found} =
               Work.list_children(ctx.packing_supplier, missing_work_item_id(), %{})
    end
  end

  describe "fetch_budget/2" do
    setup :reads_tree

    test "gives a runner the allocation of its budget", ctx do
      {:ok, _, _version} =
        report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 15})

      {:ok, _, _version} = report_spend(ctx.supplier, ctx.root, %{"amount_nano" => 5})

      assert {:ok, %{allocation: allocation}} = Work.fetch_budget(ctx.supplier, ctx.root)

      assert allocation == %{
               budget_nano: 100,
               spent_nano: 20,
               held_nano: 45,
               unallocated_nano: 35
             }
    end

    test "leaves out what an ended child held", ctx do
      {:ok, _, _version} = cancel_work_item(ctx.supplier, ctx.wrapping, %{"reason" => "No"})

      assert {:ok, %{allocation: %{held_nano: 40, unallocated_nano: 60}}} =
               Work.fetch_budget(ctx.supplier, ctx.root)
    end

    test "a child that spent more than its budget holds nothing", ctx do
      {:ok, _, _version} =
        report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 50})

      assert {:ok, %{allocation: %{spent_nano: 50, held_nano: 20, unallocated_nano: 30}}} =
               Work.fetch_budget(ctx.supplier, ctx.root)
    end

    test "gives the allocation and each child with its supplier", ctx do
      {:ok, _, _version} =
        report_spend(ctx.packing_supplier, ctx.packing, %{"amount_nano" => 15})

      {:ok, _, _version} =
        commit_work_item(ctx.packing_supplier, ctx.packing, %{"understanding" => "Ok"})

      assert {:ok, %{allocation: allocation, children: [packing, wrapping]}} =
               Work.fetch_budget(ctx.supplier, ctx.root)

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
      assert {:ok, %{children: [_, _]}} = Work.fetch_budget(ctx.member, ctx.root)
      assert {:error, :not_found} = Work.fetch_budget(ctx.packing_supplier, ctx.root)

      assert {:error, :not_found} =
               Work.fetch_budget(ctx.packing_supplier, missing_work_item_id())
    end
  end

  describe "commands" do
    setup :reads_tree

    test "refuse a runner of another Floor before its Revision is read", ctx do
      stranger = stranger()

      assert {:error, {:forbidden, message}} =
               commit_work_item(stranger, ctx.root, %{"understanding" => "Mine"})

      assert message == "Only the Worker of Work Item #{ctx.root} can commit it."

      assert {:error, {:forbidden, _}} =
               create_child_work_item(stranger, ctx.root, %{
                 "title" => "Mine",
                 "request" => "Mine",
                 "budget_nano" => 1,
                 "supplier" => "packer"
               })

      assert {:error, :not_found} =
               commit_work_item(ctx.supplier, missing_work_item_id(), %{
                 "understanding" => "Mine"
               })
    end
  end

  defp item(scope, id), do: Work.get_work_item!(scope, id)

  defp events(stream) do
    {:ok, recorded} = EventStore.read(stream)
    Enum.map(recorded, &Codec.decode/1)
  end

  defp station(owner, revision_id, group_id, name) do
    assert {:ok, station} =
             ByID.create_station(owner, revision_id, %{
               "group_id" => group_id,
               "name" => name
             })

    station
  end

  describe "the handoff journey" do
    test "a customer and supplier hand off, pause, reject and finish with open descendants" do
      subscribers = WorkSubscribers.all()

      customer =
        AccountsFixtures.user_fixture() |> Ecto.Changeset.change(role: :owner) |> Repo.update!()

      customer = Accounts.scope_for_user(customer)
      {:ok, floor} = CrossContext.create_floor(customer, %{"name" => "Handoff journey"})
      {:ok, %{data: [group]}} = Revisions.list_groups(customer, floor.default_revision_id, %{})
      _supplier = station(customer, floor.default_revision_id, group.id, "supplier")
      helper = station(customer, floor.default_revision_id, group.id, "helper")

      assert {:ok, order, _version} =
               submit_work_order(customer, %{
                 "floor_id" => floor.id,
                 "title" => "Delivery",
                 "request" => " ",
                 "budget_nano" => 100,
                 "attachments" => [%{"label" => "Scope", "url" => "https://example.com/scope"}]
               })

      root = to_string(order.root_work_item_id)
      order_id = to_string(order.id)

      assert {:ok, %{token: token}} = mint_worker_token(root)
      assert {:ok, runner} = authenticate_token(token)

      assert {:error, {:forbidden, _}} =
               act(customer, root, "commit", %{"understanding" => "Ready"})

      assert {:ok, %{state: "pushed_back", push_back_count: 1}} =
               act(runner, root, "push_back", %{"reasons" => "Please clarify"})

      assert {:ok, child} =
               create_child(runner, root, %{
                 "supplying_station_id" => helper.id,
                 "title" => "Investigate",
                 "request" => "Check the inputs",
                 "budget_nano" => 50
               })

      assert {:ok, %{state: "in_handoff", push_back_count: 1}} =
               act(customer, root, "amend", %{"reply" => "Updated", "request" => "Deliver"})

      assert {:ok, _} = act(runner, root, "commit", %{"understanding" => "Ready"})

      assert {:ok, _, _version} =
               report_spend(runner, root, %{
                 "amount_nano" => 100,
                 "input_tokens" => 3,
                 "model" => "example-model"
               })

      assert %{state: "paused", spent_nano: 100, own_spend_nano: 100} = item(customer, root)

      assert [%{amount_nano: 100, input_tokens: 3, output_tokens: nil, model: "example-model"}] =
               for(%WorkItemSpendReported{} = event <- events(order_id), do: event)

      assert %{state: "in_handoff"} = item(customer, child.id)

      assert {:ok, %{state: "in_work"}} =
               act(customer, root, "change_budget", %{"delta_nano" => 1})

      assert {:ok, %{session: %{"status" => "gave_up"}}} =
               Runtime.report_session(Scope.system(), root, %{
                 "status" => "gave_up",
                 "reason" => "Stuck",
                 "run" => 1
               })

      WorkSubscribers.run(subscribers)

      assert %{blockers: [%{reason: "gave_up"}]} = item(customer, root)

      assert {:ok, _} = CrossContext.act_on_item(customer, root, "retry", %{})
      WorkSubscribers.run(subscribers)
      assert %{blockers: []} = item(customer, root)

      attachment = %{"label" => "Result", "url" => "https://example.com/result"}

      assert {:ok, _} =
               act(runner, root, "return", %{
                 "result" => "Delivered",
                 "attachments" => [attachment]
               })

      WorkSubscribers.run(subscribers)

      assert %{state: "in_review", returned_attempt: 1, attachments: attachments} =
               item(customer, root)

      assert [
               %{kind: "input", attempt: 1, label: "Scope"},
               %{kind: "returned", attempt: 1, label: "Result", url: "https://example.com/result"}
             ] = Enum.sort_by(attachments, & &1.kind)

      assert {:ok, _} = act(customer, root, "reject", %{"reason" => "One more pass"})

      assert %{
               state: "in_work",
               attempt: 2,
               returned_attempt: 1,
               result_text: %{body: "Delivered"},
               commitment_text: %{body: "Ready"}
             } = item(customer, root)

      WorkSubscribers.run(subscribers)

      assert {:ok, %{data: [rejection]}} =
               Work.list_history(customer, order_id, %{"kind" => "rejected"})

      assert %{detail: %{"attempt" => 1}, reason_text: %{body: "One more pass"}} = rejection

      assert {:ok, _} = act(runner, root, "return", %{"result" => "Delivered again"})
      assert {:ok, %{state: "accepted"}} = act(customer, root, "accept", %{})
      assert %{state: "in_handoff"} = item(customer, child.id)
      assert %{state: "accepted"} = item(customer, root)
    end
  end

  describe "attachments of children and results" do
    @describetag :tmp_dir
    setup :attachments_floor

    test "a supplier attaches to a child what it can read", ctx do
      {_work_order, root, supplier} = submit_attached(ctx)

      child = %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      }

      assert {:error, {:rule, "attachments[0].file_sha256 must be" <> _}} =
               create_child_work_item(
                 supplier,
                 root,
                 Map.put(child, "attachments", [%{"label" => "X", "file_sha256" => ctx.other}])
               )

      assert {:error, %Ecto.Changeset{}} =
               create_child_work_item(supplier, root, Map.put(child, "attachments", "x"))

      assert {:ok, work_order, _version} =
               create_child_work_item(
                 supplier,
                 root,
                 Map.put(child, "attachments", [
                   %{"label" => "Address", "file_sha256" => ctx.input}
                 ])
               )

      WorkSubscribers.run(ctx.subscribers)
      [child_id] = work_order.work_items[root].child_ids
      assert attachment_rows(child_id) == [{"input", 1, "Address", nil, ctx.input}]

      child_supplier = worker_scope(child_id)
      assert {:ok, %{sha256: _}} = Work.fetch_input_file(child_supplier, child_id, ctx.input)
    end

    test "a supplier returns what it can read, and keeps reading it after a rejection", ctx do
      {work_order, root, supplier} = submit_attached(ctx)
      {:ok, _, _version} = commit_work_item(supplier, root, %{"understanding" => "I will"})

      returned = %{
        "result" => "Done",
        "attachments" => [
          %{"label" => "Address", "file_sha256" => ctx.input},
          %{"label" => "Photo", "url" => "https://example.com/photo"}
        ]
      }

      assert {:error, {:rule, "attachments[0].file_sha256 must be" <> _}} =
               return_work_item(supplier, root, %{
                 "result" => "Done",
                 "attachments" => [%{"label" => "X", "file_sha256" => ctx.other}]
               })

      assert {:ok, _, _version} = return_work_item(supplier, root, returned)

      assert %WorkItemReturned{attachments: [%{file_sha256: input}, %{url: url}]} =
               List.last(stored_events(work_order))

      assert {input, url} == {ctx.input, "https://example.com/photo"}

      {:ok, _, _version} = reject_work_item(ctx.member, root, %{"reason" => "Again"})
      assert {:ok, _, _version} = return_work_item(supplier, root, returned)
      WorkSubscribers.run(ctx.subscribers)

      assert [
               {"input", 1, _, _, _},
               {"input", 1, _, _, _},
               {"returned", 1, "Address", nil, _},
               {"returned", 1, "Photo", _, nil},
               {"returned", 2, "Address", nil, _},
               {"returned", 2, "Photo", _, nil}
             ] = attachment_rows(root)

      assert readable?(supplier, ctx.floor.id, ctx.input)
    end
  end
end
