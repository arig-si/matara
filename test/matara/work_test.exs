defmodule Matara.Work.WorkTest do
  use Matara.DataCase, async: true

  alias Ecto.Query.CastError
  alias Matara.AcceptanceFixtures
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.EventStore
  alias Matara.Floors
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Revisions.Revision
  alias Matara.Work
  alias Matara.Work.Codec
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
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
  alias Matara.Work.Text
  alias Matara.Work.Views
  alias Matara.Work.WorkOrder

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    viewer = Accounts.scope_for_user(AcceptanceFixtures.user(:viewer))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Work"})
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

  defp rebuild(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))

    recorded
    |> Enum.map(&Codec.decode/1)
    |> Enum.reduce(%WorkOrder{}, &WorkOrder.apply_event(&2, &1))
  end

  defp stored_events(work_order) do
    {:ok, recorded} = EventStore.read(to_string(work_order.id))

    recorded
    |> Enum.map(&Codec.decode/1)
    |> Enum.reject(&match?(%Matara.Work.Events.WorkItemWorkerAssigned{}, &1))
  end

  test "submits a Work Order to its own stream", ctx do
    attrs = Map.put(ctx.attrs, "customer_email", ctx.member.user.email)

    assert {:ok, %WorkOrder{status: :submitted} = work_order, _version} =
             Work.submit_work_order(ctx.owner, attrs)

    assert TypeID.prefix(work_order.id) == Ids.work_order_prefix()
    assert TypeID.prefix(work_order.root_work_item_id) == Ids.work_item_prefix()
    assert work_order.revision_id == ctx.floor.default_revision_id
    assert work_order.customer_id == ctx.member.subject_id
    assert work_order.submitted_by_user_id == ctx.owner.subject_id
    assert %{station_id: station_id} = work_order.work_items[work_order.root_work_item_id]
    assert station_id == ctx.station.id

    assert [%WorkOrderCreated{}, %WorkOrderSubmitted{}, %WorkItemCreated{}] =
             stored_events(work_order)

    assert rebuild(work_order) == work_order
    assert Repo.get!(Revision, ctx.floor.default_revision_id).frozen
  end

  test "lets members submit and refuses others", ctx do
    assert {:ok, %WorkOrder{}, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
    assert {:error, :forbidden} = Work.submit_work_order(ctx.viewer, ctx.attrs)
  end

  test "returns invalid input before freezing the Revision", ctx do
    assert {:error, %Ecto.Changeset{} = changeset} =
             Work.submit_work_order(ctx.member, Map.delete(ctx.attrs, "title"))

    assert %{title: ["can't be blank"]} = errors_on(changeset)
    refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
  end

  test "refuses a customer who is not a user", ctx do
    attrs = Map.put(ctx.attrs, "customer_id", Ecto.UUID.generate())

    assert {:error, changeset} = Work.submit_work_order(ctx.member, attrs)
    assert %{customer_id: ["must identify a user"]} = errors_on(changeset)
  end

  test "keeps the Revision unfrozen when a Profile is not available", ctx do
    attrs = Map.put(ctx.attrs, "profile", "missing")

    assert {:error, {:rule, "profile must name an available Profile" <> _}} =
             Work.submit_work_order(ctx.member, attrs)

    refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
  end

  test "keeps the Revision unfrozen when a Station needs an Extension that is not registered",
       ctx do
    {:ok, _} =
      ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
        "group_id" => ctx.group.id,
        "name" => "aa",
        "extensions" => %{"com.example.tickets" => %{}}
      })

    assert {:error,
            {:rule, "Station aa requires Extension com.example.tickets, which is not registered."}} =
             Work.submit_work_order(ctx.member, ctx.attrs)

    refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen
  end

  test "keeps the Revision unfrozen when a Station needs a Floor secret that is not set", ctx do
    {:ok, _} =
      ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
        "group_id" => ctx.group.id,
        "name" => "sales",
        "mcp_servers" => [
          %{
            "name" => "crm",
            "url" => "http://host.docker.internal:8787/mcp",
            "headers" => %{"Authorization" => %{"secret" => "crm-token"}}
          }
        ]
      })

    assert {:error, {:rule, "Station sales requires Floor secret crm-token, which is not set."}} =
             Work.submit_work_order(ctx.member, ctx.attrs)

    refute Repo.get!(Revision, ctx.floor.default_revision_id).frozen

    {:ok, _} = Floors.set_secret(ctx.owner, ctx.floor.id, "crm-token", "Bearer fixture")
    assert {:ok, %WorkOrder{}, _version} = Work.submit_work_order(ctx.member, ctx.attrs)

    secret = Floors.get_secret!(ctx.owner, ctx.floor.id, "crm-token")
    {:ok, _} = Floors.delete_secret(ctx.owner, secret)
    assert {:error, {:rule, _}} = Work.submit_work_order(ctx.member, ctx.attrs)
  end

  describe "get_work_order/2" do
    test "reads the submitted Work Order and its root Work Item back from the views", ctx do
      attrs =
        Map.merge(ctx.attrs, %{
          "customer_email" => ctx.member.user.email,
          "due_on" => "2026-12-31",
          "acceptance" => "Delivered"
        })

      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, attrs)
      id = submitted.id
      root_id = submitted.root_work_item_id
      floor_id = ctx.floor.id
      revision_id = ctx.floor.default_revision_id
      customer_id = ctx.member.subject_id
      station_id = ctx.station.id

      assert %Views.WorkOrder{
               id: ^id,
               floor_id: ^floor_id,
               revision_id: ^revision_id,
               customer_id: ^customer_id,
               due_on: ~D[2026-12-31],
               status: "submitted",
               submitted_by_user_id: submitted_by,
               root_work_item_id: ^root_id,
               root_work_item: %Views.WorkItem{
                 id: ^root_id,
                 work_order_id: ^id,
                 station_id: ^station_id,
                 title: "Delivery",
                 request_text: %Text{body: "Prepare the delivery"},
                 acceptance_text: %Text{body: "Delivered"},
                 budget_nano: 100
               }
             } = Work.get_work_order!(ctx.owner, to_string(id))

      assert submitted_by == ctx.member.subject_id
      assert %Views.WorkOrder{id: ^id} = Work.get_work_order!(ctx.viewer, id)
    end

    test "lets a runner see the Work Order of its own Work Item only", ctx do
      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      {:ok, other, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      runner = runner(submitted.root_work_item_id)

      assert %Views.WorkOrder{} = Work.get_work_order!(runner, submitted.id)

      for id <- [other.id, missing_work_order_id()] do
        assert_raise Ecto.NoResultsError, fn -> Work.get_work_order!(runner, id) end
      end

      assert {:error, :not_found} = CrossContext.list_history(runner, other.id, %{})
    end

    test "is not found for an unknown Work Order id and raises a cast error for a malformed one",
         ctx do
      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)

      for id <- [Ids.new_work_order_id(), Ecto.UUID.generate()] do
        assert_raise Ecto.NoResultsError, fn -> Work.get_work_order!(ctx.owner, id) end
      end

      for id <- [submitted.root_work_item_id, "x"] do
        assert_raise CastError, fn -> Work.get_work_order!(ctx.owner, id) end
      end
    end
  end

  describe "list_work_orders/2" do
    setup ctx do
      {:ok, one, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      {:ok, two, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      [first, second] = Enum.sort_by([one, two], &TypeID.uuid_bytes(&1.id))
      %{first: first, second: second}
    end

    defp ids(%{data: data}), do: Enum.map(data, & &1.id)

    test "lists Work Orders with their root Work Item in id order", ctx do
      assert {:ok, %{data: [first, second], next_after: nil}} =
               Work.list_work_orders(ctx.owner, %{"floor_id" => ctx.floor.id})

      assert first.id == ctx.first.id

      assert %Views.WorkItem{
               title: "Delivery",
               request_text: %Text{body: "Prepare the delivery"},
               acceptance_text: nil
             } = first.root_work_item

      assert second.id == ctx.second.id

      assert {:ok, page} =
               Work.list_work_orders(ctx.viewer, %{
                 "floor_id" => ctx.floor.id,
                 "order" => "desc"
               })

      assert ids(page) == [ctx.second.id, ctx.first.id]
    end

    test "filters by floor", ctx do
      {:ok, other_floor} =
        CrossContext.create_floor(ctx.owner, %{"name" => "Work without orders"})

      assert {:ok, %{data: []}} =
               Work.list_work_orders(ctx.owner, %{"floor_id" => other_floor.id})
    end

    test "pages after a cursor", ctx do
      assert {:ok, %{data: [_], next_after: cursor} = page} =
               Work.list_work_orders(ctx.owner, %{"floor_id" => ctx.floor.id, "limit" => 1})

      assert ids(page) == [ctx.first.id]
      assert cursor == to_string(ctx.first.id)

      assert {:ok, page} =
               Work.list_work_orders(ctx.owner, %{
                 "floor_id" => ctx.floor.id,
                 "limit" => 1,
                 "after" => cursor
               })

      assert ids(page) == [ctx.second.id]

      assert {:error, %Ecto.Changeset{}} =
               Work.list_work_orders(ctx.owner, %{"after" => Ecto.UUID.generate()})
    end

    test "refuses a runner", ctx do
      runner = runner(ctx.first.root_work_item_id)

      assert {:error, {:forbidden, "Only a user can list Work Orders."}} =
               Work.list_work_orders(runner, %{})
    end
  end

  describe "handoff and review" do
    setup ctx do
      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id

      %{
        submitted: submitted,
        root: root,
        supplier: runner(root)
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
               Work.push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      assert %{state: "pushed_back", push_back_count: 1} = view(root)

      assert {:ok, _, _version} =
               Work.amend_work_item(ctx.owner, to_string(root), %{
                 "reply" => "Home",
                 "title" => "Delivery home"
               })

      assert %{state: "in_handoff", title: "Delivery home", push_back_count: 1} = view(root)

      assert {:ok, _, _version} =
               Work.commit_work_item(ctx.supplier, root, %{"understanding" => "I will deliver"})

      assert {:ok, _, _version} = Work.return_work_item(ctx.supplier, root, %{"result" => "Done"})
      assert %{state: "in_review", returned_attempt: 1} = view(root)

      assert {:ok, _, _version} =
               Work.reject_work_item(ctx.member, root, %{"reason" => "Wrong door"})

      assert %{state: "in_work", attempt: 2} = view(root)

      assert {:ok, _, _version} =
               Work.return_work_item(ctx.supplier, root, %{"result" => "Done again"})

      assert {:ok, %WorkOrder{} = work_order, _version} =
               Work.accept_work_item(ctx.member, root, %{})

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
      assert rebuild(work_order) == work_order
    end

    test "uses the push back rounds of the Work Order's Revision", ctx do
      Repo.update_all(
        from(revision in Revision, where: revision.id == ^ctx.floor.default_revision_id),
        set: [handoff_rounds: 1]
      )

      assert {:ok, _, _version} =
               Work.push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "?"})

      assert {:ok, _, _version} = Work.amend_work_item(ctx.member, ctx.root, %{"reply" => "Home"})

      assert {:error, {:rule, "You have used all 1 rounds of push back" <> _}} =
               Work.push_back_work_item(ctx.supplier, ctx.root, %{"reasons" => "?"})
    end

    test "returns refusals without appending", ctx do
      assert {:error, {:forbidden, message}} =
               Work.commit_work_item(ctx.member, ctx.root, %{"understanding" => "Me"})

      assert message == "Only the Worker of Work Item #{ctx.root} can commit it."

      assert {:error, {:rule, _message}} = Work.accept_work_item(ctx.member, ctx.root, %{})
      assert length(stored_events(ctx.submitted)) == 3
      assert %{state: "in_handoff"} = view(ctx.root)
    end

    test "returns invalid input before reading the Work Order", ctx do
      assert {:error, %Ecto.Changeset{} = changeset} =
               Work.reject_work_item(ctx.member, Ids.new_work_item_id(), %{"reason" => ""})

      assert %{reason: ["must say what the supplier should change"]} = errors_on(changeset)
    end

    test "is not found for an id that is not a Work Item", ctx do
      for id <- [Ids.new_work_item_id(), Ecto.UUID.generate()] do
        assert {:error, :not_found} =
                 Work.commit_work_item(ctx.supplier, id, %{"understanding" => "Me"})
      end

      for id <- [ctx.submitted.id, "x"] do
        assert_raise CastError, fn ->
          Work.commit_work_item(ctx.supplier, id, %{"understanding" => "Me"})
        end
      end
    end
  end

  describe "texts" do
    setup ctx do
      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id

      %{
        submitted: submitted,
        root: root,
        supplier: runner(root)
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
        Work.push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      {:ok, _, _version} =
        Work.amend_work_item(ctx.member, root, %{
          "reply" => "Home",
          "request" => "Prepare the delivery at home",
          "acceptance" => "At the door"
        })

      {:ok, _, _version} =
        Work.commit_work_item(ctx.supplier, root, %{"understanding" => "I will"})

      {:ok, _} = Work.post_ask(ctx.supplier, root, %{"text" => "Which door?"})
      {:ok, _, _version} = Work.return_work_item(ctx.supplier, root, %{"result" => "Done"})
      {:ok, _, _version} = Work.reject_work_item(ctx.member, root, %{"reason" => "Wrong door"})
      {:ok, _, _version} = Work.cancel_work_item(ctx.member, root, %{"reason" => "Not needed"})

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
        Work.push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      before = Repo.get!(Views.WorkItem, root).request_text_id

      {:ok, _, _version} =
        Work.amend_work_item(ctx.member, root, %{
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
        Work.push_back_work_item(ctx.supplier, root, %{"reasons" => "Which address?"})

      {:ok, _, _version} =
        Work.amend_work_item(ctx.member, root, %{
          "reply" => "Keep it",
          "request" => "Prepare the delivery"
        })

      assert %WorkItemAmended{request_text_id: nil} = List.last(stored_events(ctx.submitted))
    end

    test "stores a text once in its Work Order", ctx do
      {:ok, _} = Work.post_ask(ctx.supplier, ctx.root, %{"text" => "Which door?"})
      {:ok, _} = Work.post_ask(ctx.supplier, ctx.root, %{"text" => "Which door?"})

      assert Enum.sort(texts(ctx.submitted)) == ["Prepare the delivery", "Which door?"]

      {:ok, other, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      assert texts(other) == ["Prepare the delivery"]
    end

    test "writes no text for a refused command", ctx do
      {:ok, _, _version} =
        Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "I will"})

      assert {:error, {:rule, _}} =
               Work.commit_work_item(ctx.supplier, ctx.root, %{"understanding" => "Again"})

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

      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id

      %{
        packer: packer,
        submitted: submitted,
        root: root,
        supplier: runner(root)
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
               Work.create_child_work_item(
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
               Work.create_child_work_item(
                 ctx.supplier,
                 ctx.root,
                 child_attrs(%{"supplying_station_id" => ctx.packer.id})
               )

      assert [_, _, _, %WorkItemCreated{}, %WorkItemCreated{}] = stored_events(ctx.submitted)
    end

    test "refuses a Station the parent does not send to", ctx do
      assert {:error, {:rule, "supplier must name a Station you send to" <> _}} =
               Work.create_child_work_item(
                 ctx.supplier,
                 ctx.root,
                 child_attrs(%{"supplier" => "lead"})
               )

      assert {:error, :not_found} =
               Work.create_child_work_item(
                 ctx.supplier,
                 ctx.root,
                 child_attrs(%{"supplying_station_id" => Ecto.UUID.generate()})
               )

      assert length(stored_events(ctx.submitted)) == 3
    end

    test "refuses a budget over the parent's unallocated budget", ctx do
      attrs = child_attrs(%{"supplier" => "packer", "budget_nano" => 101})

      assert {:error, {:rule, "budget of" <> _}} =
               Work.create_child_work_item(ctx.supplier, ctx.root, attrs)
    end

    test "takes a child through handoff and review with its parent's runner as customer", ctx do
      {:ok, work_order, _version} =
        Work.create_child_work_item(
          ctx.supplier,
          ctx.root,
          child_attrs(%{"supplier" => "packer"})
        )

      child = only_child(work_order, ctx.root)
      child_supplier = runner(child.id)

      assert {:ok, _, _version} =
               Work.commit_work_item(child_supplier, child.id, %{"understanding" => "OK"})

      assert {:ok, _, _version} =
               Work.return_work_item(child_supplier, child.id, %{"result" => "Packed"})

      assert {:error, {:forbidden, message}} = Work.accept_work_item(ctx.member, child.id, %{})
      assert message == "Only the customer of Work Item #{child.id} can accept it."
      assert {:ok, _, _version} = Work.accept_work_item(ctx.supplier, child.id, %{})
      assert %{state: "accepted"} = view(child.id)
    end

    test "cancels a Work Item and the open ones below it, and shows them cancelled", ctx do
      {:ok, work_order, _version} =
        Work.create_child_work_item(
          ctx.supplier,
          ctx.root,
          child_attrs(%{"supplier" => "packer"})
        )

      child = only_child(work_order, ctx.root)

      assert {:error, {:forbidden, _}} =
               Work.cancel_work_item(ctx.supplier, ctx.root, %{"reason" => "Stop"})

      assert {:ok, work_order, _version} =
               Work.cancel_work_item(ctx.member, ctx.root, %{"reason" => "Not needed"})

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

      assert rebuild(work_order) == work_order

      assert {:error, {:rule, "Work Item " <> _}} =
               Work.cancel_work_item(ctx.member, ctx.root, %{})
    end
  end

  describe "spend and budget" do
    setup ctx do
      {:ok, _} =
        ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
          "group_id" => ctx.station.group_id,
          "name" => "packer"
        })

      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id
      supplier = runner(root)

      {:ok, work_order, _version} =
        Work.create_child_work_item(supplier, root, %{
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
        packer: runner(child)
      }
    end

    test "counts spend up the tree, pauses at the budget and resumes when it is raised", ctx do
      assert {:ok, _, _version} =
               Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      assert {:error, {:forbidden, _}} =
               Work.report_spend(ctx.supplier, ctx.child, %{"amount_nano" => 5})

      assert {:ok, _, _version} =
               Work.report_spend(ctx.packer, ctx.child, %{"amount_nano" => 40, "model" => "m"})

      assert %{state: "paused", spent_nano: 40, own_spend_nano: 40, budget_nano: 40} =
               view(ctx.child)

      assert %{state: "in_handoff", spent_nano: 40, own_spend_nano: 0} = view(ctx.root)

      assert {:error, {:rule, "A Station can only add budget to a child item."}} =
               Work.change_budget(ctx.supplier, ctx.child, %{"delta_nano" => -1})

      assert {:error, {:forbidden, _}} =
               Work.change_budget(ctx.packer, ctx.child, %{"delta_nano" => 1})

      assert {:ok, _, _version} =
               Work.change_budget(ctx.supplier, ctx.child, %{"delta_nano" => 10})

      assert %{state: "in_work", budget_nano: 50} = view(ctx.child)

      assert {:ok, work_order, _version} =
               Work.change_budget(ctx.member, ctx.root, %{"delta_nano" => -10})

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

      assert rebuild(work_order) == work_order
    end
  end

  describe "asks" do
    setup ctx do
      {:ok, _} =
        ByID.create_station(ctx.owner, ctx.floor.default_revision_id, %{
          "group_id" => ctx.station.group_id,
          "name" => "packer"
        })

      {:ok, submitted, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      root = submitted.root_work_item_id
      supplier = runner(root)

      {:ok, work_order, _version} =
        Work.create_child_work_item(supplier, root, %{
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
        packer: runner(child)
      }
    end

    defp ask(runner, work_item_id, text, attrs \\ %{}) do
      {:ok, ask} = Work.post_ask(runner, work_item_id, Map.put(attrs, "text", text))
      to_string(ask.id)
    end

    defp ask_view(id),
      do:
        Views.Ask
        |> Repo.get!(id |> Ids.parse_ask_id() |> elem(1))
        |> Repo.preload([:text, :answer_text])

    test "asks the member, who answers by the Ask's id alone", ctx do
      ask_id = ask(ctx.supplier, ctx.root, "Which door?", %{"wait" => true})
      member_id = ctx.member.subject_id

      assert %{state: :open, asked_to_kind: :user, asked_to_id: ^member_id, wait: true} =
               ask_view(ask_id)

      assert {:error, {:forbidden, message}} =
               Work.answer_ask(ctx.viewer, ask_id, %{"answer" => "Back"})

      assert message == "Ask #{ask_id} is not addressed to you."

      assert {:ok, _, _version} =
               Work.answer_ask(ctx.member, ask_id, %{"answer" => "The back door"})

      assert %{
               state: :answered,
               text: %Text{body: "Which door?"},
               answer_text: %Text{body: "The back door"},
               answered_by_user_id: ^member_id
             } = ask_view(ask_id)

      assert {:error, {:rule, "Ask " <> _}} =
               Work.answer_ask(ctx.member, ask_id, %{"answer" => "Again"})

      assert [_, _, _, _, %AskAsked{}, %AskAnswered{}] = events = stored_events(ctx.submitted)

      assert map_size(Enum.reduce(events, %WorkOrder{}, &WorkOrder.apply_event(&2, &1)).asks) ==
               1
    end

    test "lets the runners of a parent and a child ask each other and the child asks about it",
         ctx do
      incoming = ask(ctx.supplier, ctx.child, "Size?")

      assert {:error, {:forbidden, _}} =
               Work.answer_ask(ctx.supplier, incoming, %{"answer" => "Large"})

      about_it =
        ask(ctx.packer, ctx.child, "The customer asks the size", %{"regarding_id" => incoming})

      assert %{asked_to_kind: :station, regarding_id: regarding_id} = ask_view(about_it)
      assert to_string(regarding_id) == incoming

      assert {:ok, _, _version} = Work.answer_ask(ctx.supplier, about_it, %{"answer" => "Large"})
      assert {:ok, _, _version} = Work.answer_ask(ctx.packer, incoming, %{"answer" => "Large"})
      assert %{state: :answered} = ask_view(incoming)
    end

    test "refuses callers who may not ask, unknown Work Item and Ask ids, and malformed Ask ids",
         ctx do
      assert {:error, {:forbidden, message}} =
               Work.post_ask(ctx.member, ctx.root, %{"text" => "Hi"})

      assert message ==
               "Only the Worker of Work Item #{ctx.root} or the Worker of its parent can ask about it."

      assert {:error, {:forbidden, _}} = Work.post_ask(ctx.packer, ctx.root, %{"text" => "Hi"})
      assert {:error, %Ecto.Changeset{}} = Work.post_ask(ctx.supplier, ctx.root, %{})

      assert_raise CastError, fn ->
        Work.post_ask(ctx.supplier, ctx.submitted.id, %{"text" => "Hi"})
      end

      assert {:error, :not_found} =
               Work.post_ask(ctx.supplier, Ids.new_work_item_id(), %{"text" => "Hi"})

      assert {:error, :not_found} =
               Work.answer_ask(ctx.member, to_string(Ids.new_ask_id()), %{"answer" => "A"})

      assert_raise CastError, fn -> Work.answer_ask(ctx.member, "nope", %{"answer" => "A"}) end
      assert length(stored_events(ctx.submitted)) == 4
    end

    test "closes the open Asks of the Work Items it accepts or cancels", ctx do
      on_child = ask(ctx.packer, ctx.child, "Box?")
      on_root = ask(ctx.supplier, ctx.root, "Door?")

      {:ok, _, _version} =
        Work.commit_work_item(ctx.packer, ctx.child, %{"understanding" => "OK"})

      {:ok, _, _version} = Work.return_work_item(ctx.packer, ctx.child, %{"result" => "Packed"})
      {:ok, _, _version} = Work.accept_work_item(ctx.supplier, ctx.child, %{})

      assert %{state: :closed, close_reason: :accepted} = ask_view(on_child)
      assert %{state: :open} = ask_view(on_root)

      {:ok, _, _version} = Work.cancel_work_item(ctx.member, ctx.root, %{})
      assert %{state: :closed, close_reason: :cancelled} = ask_view(on_root)

      assert [
               _,
               _,
               _,
               %WorkItemCreated{},
               %AskAsked{},
               %AskAsked{},
               %WorkItemCommitted{},
               %WorkItemReturned{},
               %WorkItemAccepted{},
               %AskClosed{reason: :accepted},
               %WorkItemCancelled{},
               %AskClosed{reason: :cancelled}
             ] = stored_events(ctx.submitted)
    end

    test "lists a Work Order's Asks to a user, and refuses a runner",
         ctx do
      on_root = ask(ctx.supplier, ctx.root, "Door?")
      on_child = ask(ctx.supplier, ctx.child, "Size?")
      box = ask(ctx.packer, ctx.child, "Box?")
      ids = Enum.sort([on_root, on_child, box])
      {:ok, other, _version} = Work.submit_work_order(ctx.member, ctx.attrs)
      other_supplier = runner(other.root_work_item_id)
      {:ok, _} = Work.post_ask(other_supplier, other.root_work_item_id, %{"text" => "Elsewhere"})

      assert {:ok, %{data: asks, next_after: nil}} =
               Work.list_asks(ctx.member, ctx.submitted.id, %{})

      assert Enum.map(asks, &to_string(&1.id)) == ids
      assert asks |> Enum.map(& &1.text.body) |> Enum.sort() == ["Box?", "Door?", "Size?"]
      assert Enum.all?(asks, &is_nil(&1.answer_text))

      assert {:ok, %{data: [first, second], next_after: cursor}} =
               Work.list_asks(ctx.owner, to_string(ctx.submitted.id), %{"limit" => "2"})

      assert {:ok, %{data: [third], next_after: nil}} =
               Work.list_asks(ctx.owner, ctx.submitted.id, %{"after" => cursor})

      assert Enum.map([first, second, third], &to_string(&1.id)) == ids

      assert {:error, {:forbidden, message}} = Work.list_asks(ctx.packer, ctx.submitted.id, %{})
      assert message == "Only a user can list the Asks of Work Order #{ctx.submitted.id}."
      assert {:error, :not_found} = Work.list_asks(ctx.packer, missing_work_order_id(), %{})

      assert_raise CastError, fn -> Work.list_asks(ctx.member, "nope", %{}) end

      assert {:error, {:forbidden, message}} =
               Work.list_addressed_open_asks(ctx.packer, ctx.submitted.id, %{})

      assert message =~ "Only a user can list the open Asks of Work Order"

      assert {:error, :not_found} =
               Work.list_addressed_open_asks(ctx.packer, missing_work_order_id(), %{})
    end
  end

  defp runner(work_item_id), do: worker_scope(to_string(work_item_id))
end
