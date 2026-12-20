defmodule Matara.Work.WaitingTest do
  use Matara.DataCase, async: true

  alias Matara.AcceptanceFixtures
  alias Matara.Access.Scope
  alias Matara.Accounts
  alias Matara.ByID
  alias Matara.CrossContext
  alias Matara.Ids
  alias Matara.Revisions
  alias Matara.Runtime
  alias Matara.Work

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

    {:ok, submitted, _version} =
      Work.submit_work_order(member, %{
        "floor_id" => floor.id,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    root = to_string(submitted.root_work_item_id)
    supplier = worker_scope(root)

    {:ok, work_order, _version} =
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
      packer: worker_scope(child)
    }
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

  describe "approval requests" do
    setup ctx do
      %{request: raise_request(ctx.packer)}
    end

    test "counts the waiting requests a user may answer per Work Order", ctx do
      work_order_id = ctx.work_order.id

      assert [%{work_order_id: ^work_order_id, count: 1}] =
               Repo.all(Runtime.approvals_waiting_by_work_order(ctx.member))

      assert [%{count: 1}] = Repo.all(Runtime.approvals_waiting_by_work_order(ctx.owner))
      assert [] = Repo.all(Runtime.approvals_waiting_by_work_order(ctx.stranger))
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

  test "tells whether a Floor has Work Orders", ctx do
    assert Work.floor_has_work_orders?(ctx.floor.id)
    refute Work.floor_has_work_orders?(ctx.other_floor.id)
  end
end
