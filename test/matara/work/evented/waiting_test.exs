defmodule Matara.Work.Evented.WaitingTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work.{Evented, Views}
  alias Matara.Work.Evented.Text

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    stranger = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Waiting"})
    {:ok, other_floor} = CrossContext.create_floor(owner, %{"name" => "Empty"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    station = fn name ->
      {:ok, station} =
        Revisions.create_station(owner, floor.default_revision_id, %{
          "group_id" => group.id,
          "name" => name
        })

      station
    end

    {lead, packer} = {station.("lead"), station.("packer")}

    {:ok, submitted} =
      Evented.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = %Scope{kind: :runner, subject_id: root, station_id: lead.id, run: 1}

    {:ok, work_order} =
      Evented.create_child_work_item(supplier, root, %{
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
      packer: %Scope{kind: :runner, subject_id: child, station_id: packer.id, run: 1}
    }
  end

  defp ask(runner, work_item_id, text) do
    {:ok, work_order} = Evented.ask(runner, work_item_id, %{"text" => text})
    {:ok, id} = Matara.Work.Ids.parse_work_item_id(work_item_id)
    work_order.work_items[id].ask_ids |> List.last() |> to_string()
  end

  defp raise_request(runner) do
    session = Ecto.UUID.generate()

    {:ok, _} =
      Evented.claim_approvals(runner, runner.subject_id, %{
        "runner_session_id" => session,
        "expected_epoch" => 0
      })

    {:ok, :created, request} =
      Evented.raise_approval_request(runner, runner.subject_id, %{
        "runner_session_id" => session,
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

    test "gives a person any Ask and a runner the Asks addressed to it", ctx do
      assert {:ok, %Views.Ask{text: %Text{body: "Which box?"}}} =
               Evented.get_ask(ctx.stranger, ctx.to_lead)

      assert {:ok, _} = Evented.get_ask(ctx.supplier, ctx.to_lead)
      assert {:ok, _} = Evented.get_ask(ctx.packer, ctx.to_packer)
      assert {:error, :not_found} = Evented.get_ask(ctx.supplier, ctx.to_packer)
      assert {:error, :not_found} = Evented.get_ask(ctx.packer, ctx.to_member)
      assert {:error, :not_found} = Evented.get_ask(ctx.packer, "nope")
      assert {:error, :not_found} = Evented.get_ask(%Scope{kind: :runtime}, ctx.to_member)
    end

    test "tells the recipient of an Ask and whom it is addressed to", ctx do
      {:ok, to_member} = Evented.get_ask(ctx.owner, ctx.to_member)
      {:ok, to_lead} = Evented.get_ask(ctx.owner, ctx.to_lead)
      member_id = ctx.member.subject_id
      lead_id = ctx.lead.id
      {:ok, root_id} = Matara.Work.Ids.parse_work_item_id(ctx.root)

      assert %{kind: :user, id: ^member_id} = Evented.ask_recipient(to_member)

      assert %{kind: :station, id: ^lead_id, work_item_id: ^root_id} =
               Evented.ask_recipient(to_lead)

      assert Evented.ask_addressed_to?(to_member, ctx.member)
      assert Evented.ask_addressed_to?(to_member, ctx.owner)
      refute Evented.ask_addressed_to?(to_member, ctx.stranger)
      refute Evented.ask_addressed_to?(to_member, ctx.supplier)
      assert Evented.ask_addressed_to?(to_lead, ctx.supplier)
      refute Evented.ask_addressed_to?(to_lead, ctx.packer)
      refute Evented.ask_addressed_to?(to_lead, ctx.owner)
    end

    test "lists the open Asks of a Work Order addressed to the reader", ctx do
      {:ok, page} = Evented.list_addressed_open_asks(ctx.member, ctx.work_order_id, %{})
      assert ids(page) == [ctx.to_member]
      assert [%{asked_at: %DateTime{}, text: %Text{body: "Which door?"}}] = page.data

      assert {:ok, %{data: [_]}} =
               Evented.list_addressed_open_asks(ctx.owner, ctx.work_order_id, %{})

      assert {:ok, %{data: []}} =
               Evented.list_addressed_open_asks(ctx.stranger, ctx.work_order_id, %{})

      assert {:ok, page} = Evented.list_addressed_open_asks(ctx.supplier, ctx.work_order_id, %{})
      assert ids(page) == [ctx.to_lead]

      {:ok, _} = Evented.answer_ask(ctx.member, ctx.to_member, %{"answer" => "Back"})

      assert {:ok, %{data: []}} =
               Evented.list_addressed_open_asks(ctx.member, ctx.work_order_id, %{})

      assert {:ok, page} = Evented.list_addressed_open_asks(ctx.packer, ctx.work_order_id, %{})
      assert ids(page) == [ctx.to_packer]

      assert {:error, :not_found} =
               Evented.list_addressed_open_asks(ctx.member, "wo_nope", %{})
    end

    test "counts the open Asks addressed to the reader per Station", ctx do
      lead_id = ctx.lead.id
      packer_id = ctx.packer_station.id

      assert {:ok, %{^lead_id => 1}} =
               Evented.addressed_open_ask_counts(ctx.owner, ctx.work_order_id)

      assert {:ok, counts} = Evented.addressed_open_ask_counts(ctx.supplier, ctx.work_order_id)
      assert counts == %{packer_id => 1}
      assert {:ok, %{}} = Evented.addressed_open_ask_counts(ctx.stranger, ctx.work_order_id)
    end

    test "counts the open Asks addressed to a person per Work Order", ctx do
      ask(ctx.supplier, ctx.root, "Which floor?")
      {:ok, member_ask} = Evented.get_ask(ctx.member, ctx.to_member)
      work_order_id = ctx.work_order.id

      assert [%{work_order_id: ^work_order_id, count: 2, oldest_at: oldest_at}] =
               Repo.all(Evented.open_asks_by_work_order(ctx.member))

      assert oldest_at == member_ask.asked_at
      assert [] = Repo.all(Evented.open_asks_by_work_order(ctx.stranger))
      assert [] = Repo.all(Evented.open_asks_by_work_order(ctx.supplier))
    end
  end

  describe "approval requests" do
    setup ctx do
      %{request: raise_request(ctx.packer)}
    end

    test "counts the waiting requests a person may answer per Work Order", ctx do
      work_order_id = ctx.work_order.id
      raised_at = ctx.request.raised_at

      assert [%{work_order_id: ^work_order_id, count: 1, oldest_at: ^raised_at}] =
               Repo.all(Evented.waiting_approvals_by_work_order(ctx.member))

      assert [%{count: 1}] = Repo.all(Evented.waiting_approvals_by_work_order(ctx.owner))
      assert [] = Repo.all(Evented.waiting_approvals_by_work_order(ctx.stranger))
    end

    test "lists the waiting requests of a Work Order with their Work Item and Station", ctx do
      {:ok, child_id} = Matara.Work.Ids.parse_work_item_id(ctx.child)

      assert {:ok, %{data: [request]}} =
               Evented.list_waiting_approval_requests(ctx.member, ctx.work_order_id, %{})

      assert %{work_item_id: ^child_id, station_name: "packer", title: "Run the tests"} = request

      assert {:ok, %{data: []}} =
               Evented.list_waiting_approval_requests(ctx.stranger, ctx.work_order_id, %{})

      {:ok, _} =
        Evented.answer_approval_request(ctx.owner, ctx.request.id, %{"action" => "allow_once"})

      assert {:ok, %{data: []}} =
               Evented.list_waiting_approval_requests(ctx.member, ctx.work_order_id, %{})
    end

    test "tells whether a Work Order and Work Items have a waiting request", ctx do
      {:ok, child_id} = Matara.Work.Ids.parse_work_item_id(ctx.child)
      {:ok, root_id} = Matara.Work.Ids.parse_work_item_id(ctx.root)

      assert Evented.work_order_approval_waiting?(ctx.work_order.id)
      assert Evented.approval_waiting_work_item_ids([root_id, child_id]) == MapSet.new([child_id])

      {:ok, _} =
        Evented.answer_approval_request(ctx.owner, ctx.request.id, %{"action" => "reject"})

      refute Evented.work_order_approval_waiting?(ctx.work_order.id)
      assert Evented.approval_waiting_work_item_ids([child_id]) == MapSet.new()
    end
  end

  test "counts the Work Orders that need a person", ctx do
    assert Evented.needs_you_work_order_count(ctx.member) == 0

    to_member = ask(ctx.supplier, ctx.root, "Which door?")
    request = raise_request(ctx.packer)
    assert Evented.needs_you_work_order_count(ctx.member) == 1
    assert Evented.needs_you_work_order_count(ctx.owner) == 1
    assert Evented.needs_you_work_order_count(ctx.stranger) == 0
    assert Evented.needs_you_work_order_count(ctx.supplier) == 0

    {:ok, _} = Evented.answer_ask(ctx.member, to_member, %{"answer" => "Back"})
    assert Evented.needs_you_work_order_count(ctx.member) == 1

    {:ok, _} = Evented.answer_approval_request(ctx.owner, request.id, %{"action" => "reject"})
    assert Evented.needs_you_work_order_count(ctx.member) == 0
  end

  test "tells whether a Floor has Work Orders", ctx do
    assert Evented.floor_has_work_orders?(ctx.floor.id)
    refute Evented.floor_has_work_orders?(ctx.other_floor.id)
  end
end
