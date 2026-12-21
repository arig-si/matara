defmodule MataraWeb.Flows.RunnerStartupTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  test "a run credential starts a runner against the Matara REST API" do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Runner startup"})
    [%{"id" => initial_revision}] = resource(owner, :get, "/floors/#{floor}/revisions")

    %{"id" => revision, "number" => 2} =
      resource(owner, :post, "/revisions/#{initial_revision}/fork")

    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "build",
        "prompt" => "Build the change.",
        "profiles" => [
          %{
            "name" => "default",
            "harness" => "codex",
            "model" => "example",
            "when" => "By default",
            "recommended" => true
          }
        ]
      })

    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => station})
    runtime = runtime_fixture(user)

    %{"root_work_item_id" => item_id, "id" => order} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "revision_id" => revision,
        "title" => "Startup",
        "request" => "Run the task.",
        "budget_nano" => 1_000
      })

    resource(owner, :patch, "/floors/#{floor}", %{"name" => "Renamed Floor"})

    item = "/items/#{item_id}"

    %{"token" => runner} =
      runtime_resource(runtime, :post, item <> "/runner-token", %{"run" => 1})

    assert %{
             "station_id" => ^station,
             "floor_revision_id" => ^revision,
             "load_on_start" => [],
             "skills" => []
           } = runtime_resource(runner, :get, "/runner/setup")

    assert %{
             "id" => ^item_id,
             "work_order_id" => ^order,
             "station_id" => ^station,
             "request" => "Run the task.",
             "state" => "in_handoff"
           } = runtime_resource(runner, :get, "/runner/work-item")

    assert %{
             "id" => ^station,
             "setup" => nil,
             "prompt" => "Build the change.",
             "mcp_server_names" => [],
             "profiles" => [%{"name" => "default", "harness_settings" => %{}}]
           } = runtime_resource(runner, :get, "/runner/station")

    assert [] = runtime_resource(runner, :get, "/runner/stations")

    assert %{"id" => ^revision, "number" => 2, "floor_id" => ^floor} =
             runtime_resource(runner, :get, "/runner/revision")

    assert %{"id" => ^floor, "name" => "Renamed Floor"} =
             runtime_resource(runner, :get, "/runner/floor")

    assert %{"heard" => %{"run" => 1, "at" => heard_at}} =
             runtime_resource(runner, :put, "/runner/heartbeat", %{"run" => 1})

    assert {:ok, _, 0} = DateTime.from_iso8601(heard_at)

    assert %{"session" => %{"status" => "working", "run" => 1, "turn" => 1}} =
             runtime_resource(runner, :put, "/runner/session", %{
               "status" => "working",
               "turn" => 1,
               "run" => 1
             })
  end
end
