defmodule Matara.Work.WaitingTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Runtime.Queries.Approvals
  alias Matara.Work
  alias Matara.Work.Ids
  alias Matara.Work.Queries.Asks
  alias Matara.Work.Text
  alias Matara.Work.Views

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.user(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    stranger = Accounts.scope_for_user(AcceptanceFixtures.user(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Waiting"})
    {:ok, other_floor} = CrossContext.create_floor(owner, %{"name" => "Empty"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name ->
      {:ok, station} =
        ByID.create_station(owner, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })

      station
    end

    {lead, packer} = {station.("lead"), station.("packer")}

    {:ok, submitted} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root, lead.id)

    {:ok, work_order} =
      Work.create_child_work_item(supplier, root, %{
        "title" => "Packing",
        "request" => "Pack it",
        "budget_nano" => 40,
        "supplier" => "packer"
      })

    child = to_string(hd(work_order.work_items[submitted.root_work_item_id].child_ids))

    %{
      owner: owner,
      member: member,
      stranger: stranger,
      floor: floor,
      other_floor: other_floor,
      lead: lead,
      packer_station: packer,
      work_order: submitted,
      work_order_id: to_string(submitted.id),
      root: root,
      child: child,
      supplier: supplier,
      packer: worker_scope(child, packer.id)
    }
  end

  defp ask(runner, work_item_id, text) do
    {:ok, ask} = Work.post_ask(runner, work_item_id, %{"text" => text})
    to_string(ask.id)
  end

  defp read_ask(id) do
    {:ok, id} = Work.parse_ask_id(id)
    Repo.get!(Views.Ask, id)
  end

  defp raise_request(runner) do
    record_run(runner.subject_id)

    {:ok, :created, request} =
      Runtime.raise_approval_request(Scope.system(), runner.subject_id, %{
        "run" => 1,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })

    request
  end

  defp ids(%{data: data}), do: Enum.map(data, &to_string(&1.id))

  describe "Asks" do
    setup ctx do
      %{
        to_member: ask(ctx.supplier, ctx.root, "Which door?"),
        to_lead: ask(ctx.packer, ctx.child, "Which box?"),
        to_packer: ask(ctx.supplier, ctx.child, "Ready?")
      }
    end

    test "tells whom an Ask is addressed to", ctx do
      to_member = read_ask(ctx.to_member)
      to_lead = read_ask(ctx.to_lead)

      assert Work.ask_addressed_to?(to_member, ctx.member)
      assert Work.ask_addressed_to?(to_member, ctx.owner)
      refute Work.ask_addressed_to?(to_member, ctx.stranger)
      refute Work.ask_addressed_to?(to_member, ctx.supplier)
      assert Work.ask_addressed_to?(to_lead, ctx.supplier)
      refute Work.ask_addressed_to?(to_lead, ctx.packer)
      refute Work.ask_addressed_to?(to_lead, ctx.owner)
    end

    test "lists the open Asks of a Work Order addressed to the reader", ctx do
      {:ok, page} = Work.list_addressed_open_asks(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.to_member]
      assert [%{asked_at: %DateTime{}, text: %Text{body: "Which door?"}}] = page.data

      assert {:ok, %{data: [_]}} =
               Work.list_addressed_open_asks(ctx.owner, ctx.work_order_id, %{})

      assert {:ok, %{data: []}} =
               Work.list_addressed_open_asks(ctx.stranger, ctx.work_order_id, %{})

      assert {:ok, page} = Work.list_addressed_open_asks(ctx.supplier, ctx.work_order_id, %{})
      assert ids(page) == [ctx.to_lead]

      {:ok, _} = Work.answer_ask(ctx.member, ctx.to_member, %{"answer" => "Back"})

      assert {:ok, %{data: []}} =
               Work.list_addressed_open_asks(ctx.member, ctx.work_order_id, %{})

      assert {:ok, page} = Work.list_addressed_open_asks(ctx.packer, ctx.work_order_id, %{})
      assert ids(page) == [ctx.to_packer]

      assert {:error, :not_found} =
               Work.list_addressed_open_asks(ctx.member, "wo_nope", %{})
    end

    test "counts the open Asks addressed to a user per Work Order", ctx do
      ask(ctx.supplier, ctx.root, "Which floor?")
      member_ask = read_ask(ctx.to_member)
      work_order_id = ctx.work_order.id

      assert [%{work_order_id: ^work_order_id, count: 2, oldest_at: oldest_at}] =
               Repo.all(Asks.open_addressed_by_work_order(ctx.member))

      assert oldest_at == member_ask.asked_at
      assert [] = Repo.all(Asks.open_addressed_by_work_order(ctx.stranger))
      assert [] = Repo.all(Asks.open_addressed_by_work_order(ctx.supplier))
    end
  end

  describe "approval requests" do
    setup ctx do
      %{request: raise_request(ctx.packer)}
    end

    test "counts the waiting requests a user may answer per Work Order", ctx do
      work_order_id = ctx.work_order.id
      raised_at = ctx.request.raised_at

      assert [%{work_order_id: ^work_order_id, count: 1, oldest_at: ^raised_at}] =
               Repo.all(Approvals.waiting_by_work_order(ctx.member))

      assert [%{count: 1}] = Repo.all(Approvals.waiting_by_work_order(ctx.owner))
      assert [] = Repo.all(Approvals.waiting_by_work_order(ctx.stranger))
    end

    test "lists the waiting requests of a Work Order with their Work Item and Station", ctx do
      {:ok, child_id} = Ids.parse_work_item_id(ctx.child)

      assert {:ok, %{data: [request]}} =
               Runtime.list_waiting_approval_requests(ctx.member, ctx.work_order_id, %{})

      assert %{work_item_id: ^child_id, station_name: "packer", title: "Run the tests"} = request

      assert {:ok, %{data: []}} =
               Runtime.list_waiting_approval_requests(ctx.stranger, ctx.work_order_id, %{})

      assert {:error, :not_found} =
               Runtime.list_waiting_approval_requests(ctx.member, missing_work_order_id(), %{})

      {:ok, _} =
        Runtime.answer_approval_request(ctx.owner, ctx.request.id, %{"action" => "allow_once"})

      assert {:ok, %{data: []}} =
               Runtime.list_waiting_approval_requests(ctx.member, ctx.work_order_id, %{})
    end

    test "tells whether a Work Order and Work Items have a waiting request", ctx do
      {:ok, child_id} = Ids.parse_work_item_id(ctx.child)
      {:ok, root_id} = Ids.parse_work_item_id(ctx.root)

      assert Runtime.work_order_approval_waiting?(ctx.work_order.id)
      assert Runtime.approval_waiting_work_item_ids([root_id, child_id]) == MapSet.new([child_id])

      {:ok, _} =
        Runtime.answer_approval_request(ctx.owner, ctx.request.id, %{"action" => "reject"})

      refute Runtime.work_order_approval_waiting?(ctx.work_order.id)
      assert Runtime.approval_waiting_work_item_ids([child_id]) == MapSet.new()
    end
  end

  test "counts the Work Orders that need a user, and refuses a runner", ctx do
    assert CrossContext.needs_you_order_count(ctx.member) == {:ok, 0}

    to_member = ask(ctx.supplier, ctx.root, "Which door?")
    request = raise_request(ctx.packer)
    assert CrossContext.needs_you_order_count(ctx.member) == {:ok, 1}
    assert CrossContext.needs_you_order_count(ctx.owner) == {:ok, 1}
    assert CrossContext.needs_you_order_count(ctx.stranger) == {:ok, 0}
    assert CrossContext.needs_you_order_count(ctx.supplier) == {:error, :forbidden}

    {:ok, _} = Work.answer_ask(ctx.member, to_member, %{"answer" => "Back"})
    assert CrossContext.needs_you_order_count(ctx.member) == {:ok, 1}

    {:ok, _} = Runtime.answer_approval_request(ctx.owner, request.id, %{"action" => "reject"})
    assert CrossContext.needs_you_order_count(ctx.member) == {:ok, 0}
  end

  test "tells whether a Floor has Work Orders", ctx do
    assert Work.floor_has_work_orders?(ctx.floor.id)
    refute Work.floor_has_work_orders?(ctx.other_floor.id)
  end
end
