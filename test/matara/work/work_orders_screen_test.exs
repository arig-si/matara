defmodule Matara.Work.WorkOrdersScreenTest do
  use Matara.DataCase, async: true

  alias Matara.{AcceptanceFixtures, Accounts, CrossContext, Revisions}
  alias Matara.Access.Scope
  alias Matara.Work

  @runtime %Scope{kind: :runtime}

  setup do
    owner = Accounts.scope_for_user(AcceptanceFixtures.person(:owner))
    member = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    stranger = Accounts.scope_for_user(AcceptanceFixtures.person(:member))
    {:ok, floor} = CrossContext.create_floor(owner, %{"name" => "Screen"})
    {:ok, %{data: [group]}} = Revisions.list_groups(owner, floor.default_revision_id, %{})

    {:ok, lead} =
      Revisions.create_station(owner, floor.default_revision_id, %{
        "group_id" => group.id,
        "name" => "lead"
      })

    submit = fn title ->
      {:ok, submitted} =
        Work.submit_work_order(member, %{
          "floor_id" => floor.id,
          "title" => title,
          "request" => "Do it",
          "budget_nano" => 100
        })

      root = to_string(submitted.root_work_item_id)

      %{
        id: submitted.id,
        root: root,
        supplier: %Scope{kind: :runner, subject_id: root, station_id: lead.id, run: 1}
      }
    end

    orders =
      Map.new(
        ~w(a b asked reviewed pushed accepted cancelled approval)a,
        &{&1, submit.(to_string(&1))}
      )

    {:ok, _} = Work.report_spend(orders.b.supplier, orders.b.root, %{"amount_nano" => 30})

    for crashes <- 1..3 do
      {:ok, _} =
        Work.report_actual(@runtime, orders.b.root, %{
          "value" => "crashed",
          "crashes" => crashes,
          "run" => 0
        })
    end

    {:ok, _} = Work.post_ask(orders.asked.supplier, orders.asked.root, %{"text" => "Which door?"})
    return(orders.reviewed)

    {:ok, _} =
      Work.push_back_work_item(orders.pushed.supplier, orders.pushed.root, %{
        "reasons" => "Which address?"
      })

    return(orders.accepted)
    {:ok, _} = Work.accept_work_item(member, orders.accepted.root, %{})
    {:ok, _} = Work.cancel_work_item(member, orders.cancelled.root, %{"reason" => "Late"})
    raise_request(orders.approval.supplier)

    %{owner: owner, member: member, stranger: stranger, floor: floor, orders: orders}
  end

  defp return(order) do
    {:ok, _} = Work.commit_work_item(order.supplier, order.root, %{"understanding" => "OK"})
    {:ok, _} = Work.return_work_item(order.supplier, order.root, %{"result" => "Done"})
  end

  defp raise_request(runner) do
    session = Ecto.UUID.generate()

    {:ok, _} =
      Work.claim_approvals(runner, runner.subject_id, %{
        "runner_session_id" => session,
        "expected_epoch" => 0
      })

    {:ok, :created, _request} =
      Work.raise_approval_request(runner, runner.subject_id, %{
        "runner_session_id" => session,
        "request_id" => Ecto.UUID.generate(),
        "tool_name" => "Bash",
        "title" => "Run the tests",
        "offered_actions" => ["allow_once", "reject"],
        "arguments" => %{"command" => "mix test"}
      })
  end

  defp titles(scope, limit) do
    {:ok, %{data: data, more?: more?}} = Work.list_screen_work_orders(scope, limit)
    {Enum.map(data, & &1.title), more?}
  end

  test "lists first what needs the person, then the other open ones, then the ended", ctx do
    assert titles(ctx.member, 10) ==
             {~w(asked reviewed pushed approval b a cancelled accepted), false}

    assert titles(ctx.owner, 10) ==
             {~w(asked approval pushed reviewed b a cancelled accepted), false}

    assert titles(ctx.stranger, 10) ==
             {~w(approval pushed reviewed asked b a cancelled accepted), false}
  end

  test "takes a limit and tells whether there are more", ctx do
    assert titles(ctx.member, 3) == {~w(asked reviewed pushed), true}
    assert titles(ctx.member, 5) == {~w(asked reviewed pushed approval b), true}

    assert titles(ctx.member, 8) ==
             {~w(asked reviewed pushed approval b a cancelled accepted), false}
  end

  test "gives each Work Order what the screen shows", ctx do
    {:ok, %{data: rows}} = Work.list_screen_work_orders(ctx.member, 10)
    rows = Map.new(rows, &{&1.title, &1})
    floor_id = ctx.floor.id

    assert %{
             floor_id: ^floor_id,
             state: "in_handoff",
             budget_nano: 100,
             spent_nano: 30,
             held: true,
             created_at: %DateTime{},
             ended_at: nil,
             ask_count: 0,
             approval_count: 0
           } = rows["b"]

    assert %{held: false, ask_count: 1, approval_count: 0} = rows["asked"]
    assert %{ask_count: 0, approval_count: 1} = rows["approval"]
    assert %{state: "in_review", ask_count: 0, approval_count: 0} = rows["reviewed"]
    assert %{state: "accepted", ended_at: %DateTime{}} = rows["accepted"]
    assert %{state: "cancelled", ended_at: %DateTime{}} = rows["cancelled"]
    assert rows["b"].id == ctx.orders.b.id

    {:ok, %{data: rows}} = Work.list_screen_work_orders(ctx.stranger, 10)
    assert Enum.all?(rows, &(&1.ask_count == 0 and &1.approval_count == 0))
  end

  test "refuses everyone but a person", ctx do
    runner = %Scope{kind: :runner, subject_id: to_string(ctx.orders.b.root)}

    for scope <- [runner, %Scope{kind: :runtime}],
        do: assert({:error, :forbidden} = Work.list_screen_work_orders(scope, 10))
  end
end
