defmodule Matara.Acceptance.AllocationTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  alias Matara.CrossContext
  alias Matara.Work
  alias MataraWeb.WorkItemMcp.Allocation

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
             Work.create_child(scope, root, %{
               "supplying_station_id" => build,
               "title" => "Open child",
               "request" => "Build",
               "budget_nano" => 6_000_000_000
             })

    child = to_string(child)

    assert {:ok, %{data: [%{id: listed, station_id: ^build}]}} =
             Work.list_children(scope, root, %{"limit" => 1})

    assert to_string(listed) == child

    assert {:ok, _, _version} = Work.report_spend(scope, root, %{"amount_nano" => 1_000_000_000})

    assert {:ok,
            %{
              allocation: %{
                budget_nano: 10_000_000_000,
                spent_nano: 1_000_000_000,
                held_nano: 6_000_000_000,
                unallocated_nano: 3_000_000_000
              }
            }} = Work.fetch_budget(scope, root)

    args = %{"supplier" => "build", "title" => "Second", "request" => "Build", "acceptance" => ""}

    refusal =
      "of $4.00 is more than your unallocated budget of $3.00 " <>
        "(budget $10.00, spent $1.00, held by your open items $6.00)"

    assert {:error, {:rule, "budget " <> ^refusal}} =
             Allocation.call("create_work_item", scope, Map.put(args, "budget", Decimal.new("4")))

    assert {:error, {:rule, "amount " <> ^refusal}} =
             Work.act(scope, child, "change_budget", %{"delta_nano" => 4_000_000_000})

    assert {:ok, %{state: "cancelled"}} = Work.act(scope, child, "cancel", %{})

    assert {:ok, message} =
             Allocation.call("create_work_item", scope, Map.put(args, "budget", "4"))

    assert message =~ "with budget $4.00 and profile none"
  end
end
