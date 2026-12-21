defmodule Matara.Acceptance.AllocationTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  alias Anubis.Server.Frame
  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Tools.CreateWorkItem

  test "creation and increases share the parent's remaining budget, and cancellation releases it" do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Allocation"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")

    stations = "/revisions/#{revision}/stations"
    %{"id" => lead} = resource(owner, :post, stations, %{"group_id" => group, "name" => "lead"})
    %{"id" => build} = resource(owner, :post, stations, %{"group_id" => group, "name" => "build"})
    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => lead})

    %{"root_work_item_id" => root} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Order",
        "request" => "Build",
        "budget_nano" => 10_000_000_000
      })

    runtime = runtime_fixture(user)

    token =
      runtime_resource(runtime, :post, "/items/#{root}/runner-token", %{"run" => 1})["token"]

    assert {:ok, scope} = CrossContext.authenticate_token(token)

    assert {:ok, %{id: child}} =
             create_child(scope, root, %{
               "supplying_station_id" => build,
               "title" => "Open child",
               "request" => "Build",
               "budget_nano" => 6_000_000_000
             })

    child = to_string(child)

    assert {:ok, %{data: [%{id: listed, station_id: ^build}]}} =
             Work.list_children(scope, root, %{"limit" => 1})

    assert to_string(listed) == child

    assert {:ok, _, _version} = report_spend(scope, root, %{"amount_nano" => 1_000_000_000})

    assert {:ok,
            %{
              budget_nano: 10_000_000_000,
              spent_nano: 1_000_000_000,
              held_nano: 6_000_000_000,
              unallocated_nano: 3_000_000_000
            }} = Work.fetch_budget(scope, root)

    args = %{
      "supplier" => "build",
      "title" => "Second",
      "request" => "Build",
      "acceptance" => "",
      "budget_nano" => 4_000_000_000
    }

    refusal =
      "of $4.00 is more than your unallocated budget of $3.00 " <>
        "(budget $10.00, spent $1.00, held by your open items $6.00)"

    assert %{isError: true, structured_content: %{code: :rule, message: "budget " <> ^refusal}} =
             create_work_item(scope, args)

    assert {:error, {:rule, "amount " <> ^refusal}} =
             act(scope, child, "change_budget", %{"delta_nano" => 4_000_000_000})

    assert {:ok, %{state: "cancelled"}} = act(scope, child, "cancel", %{})

    assert %{isError: false, structured_content: %{"budget_nano" => 4_000_000_000}} =
             create_work_item(scope, args)
  end

  defp create_work_item(scope, args) do
    assert {:ok, params} = CreateWorkItem.mcp_schema(args)

    assert {:reply, response, _frame} =
             CreateWorkItem.execute(params, Frame.new(%{current_scope: scope}))

    response
  end
end
