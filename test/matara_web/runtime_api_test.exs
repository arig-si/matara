defmodule MataraWeb.RuntimeApiTest do
  use MataraWeb.ConnCase, async: true

  import Ecto.Query
  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Repo
  alias Matara.Work
  alias Matara.Work.Views.WorkItem

  @refused "Only a Runtime Implementation can call this route."
  @runner_refused "Only the Runner of a Work Item can call this route."

  setup do
    {user, owner} = owner_fixture()
    %{owner: owner, runtime: runtime_fixture(user)}
  end

  test "serves its OpenAPI document without a token" do
    document = build_conn() |> get("/runtime/v1/openapi.json") |> json_response(200)
    assert %{"info" => %{"title" => "Matara Runtime API"}} = document
    assert Enum.all?(Map.keys(document["paths"]), &String.starts_with?(&1, "/runtime/v1/"))
  end

  test "serves only a runtime token", ctx do
    id = Ecto.UUID.generate()
    %{"id" => floor} = resource(ctx.owner, :post, "/floors", %{"name" => "Runtime"})

    for {method, path} <- [
          {:get, "/floors"},
          {:get, "/floors/#{floor}/runs"},
          {:post, "/items/#{id}/runner-token"},
          {:put, "/items/#{id}/run/state"}
        ] do
      assert %{"errors" => %{"detail" => @refused}} =
               ctx.owner |> runtime_request(method, path) |> json_response(403)

      assert "invalid" |> runtime_request(method, path) |> json_response(401)
    end

    assert [%{"id" => ^floor}] =
             runtime_resource(ctx.runtime, :get, "/floors")
  end

  test "serves the Runner's routes only to a runner token", ctx do
    id = Ecto.UUID.generate()

    for {method, path} <- [
          {:get, "/runner/work-item"},
          {:get, "/runner/setup"},
          {:get, "/runner/skills/review"},
          {:put, "/runner/heartbeat"},
          {:put, "/runner/parked"},
          {:put, "/runner/session"},
          {:post, "/runner/transcript"},
          {:post, "/runner/approval-requests"},
          {:get, "/runner/approval-requests/#{id}"},
          {:put, "/runner/approval-requests/#{id}/close"},
          {:put, "/runner/approval-diagnostics/#{id}"}
        ],
        token <- [ctx.owner, ctx.runtime] do
      assert %{"errors" => %{"detail" => @runner_refused}} =
               token |> runtime_request(method, path) |> json_response(403)

      assert "invalid" |> runtime_request(method, path) |> json_response(401)
    end
  end

  test "reports on the Work Item the runner token names", ctx do
    %{item: item, runner: runner} = launch_runner(ctx)
    assert Repo.get!(WorkItem, item).worker == "runner:#{item}"

    assert %{"work_item_id" => ^item} =
             runtime_resource(runner, :put, "/runner/heartbeat", %{"run" => 1})

    assert runner |> runtime_request(:put, "/runner/parked") |> response(204)

    assert %{"data" => %{"work_item_id" => ^item}} =
             runner
             |> runtime_request(:post, "/runner/transcript", %{"turn" => 1, "jsonl" => "{}\n"})
             |> json_response(200)

    runtime_resource(ctx.runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})
    Oban.drain_queue(queue: :default, with_safety: false)

    assert runner
           |> runtime_request(:put, "/runner/heartbeat", %{"run" => 1})
           |> json_response(401)
  end

  test "refuses to mint a token when the Work Item cannot be assigned", ctx do
    %{item: item} = launch_runner(ctx)
    resource(ctx.owner, :post, "/items/#{item}/actions/cancel", %{"reason" => "Late"})

    assert ctx.runtime
           |> runtime_request(:post, "/items/#{item}/runner-token", %{"run" => 2})
           |> json_response(409)

    assert %{run: 1} = Matara.Runtime.current_run(item)
  end

  test "refuses a runner token once its Work Item ended over an hour ago", ctx do
    %{item: item, runner: runner} = launch_runner(ctx)
    resource(ctx.owner, :post, "/items/#{item}/actions/cancel", %{"reason" => "Late"})

    assert runner |> runtime_request(:put, "/runner/parked") |> response(204)

    {:ok, id} = Work.parse_work_item_id(item)
    ended_at = DateTime.shift(DateTime.utc_now(), hour: -1, second: -1)
    {1, _} = Repo.update_all(where(WorkItem, id: ^id), set: [ended_at: ended_at])

    assert runner |> runtime_request(:put, "/runner/parked") |> json_response(401)
  end

  test "answers a bad request of a runner in the REST error shape", ctx do
    %{runner: runner} = launch_runner(ctx)

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{runner}")
      |> put_req_header("content-type", "application/json")

    for path <- ["/runtime/v1/runner/transcript", "/runtime/v1/runner/approval-requests"] do
      assert %{"errors" => %{"detail" => "Malformed request"}} =
               conn |> post(path, "{") |> json_response(400)

      assert %{"errors" => %{"request" => ["requires a JSON object"]}} =
               conn |> post(path, "") |> json_response(422)
    end
  end

  test "answers a bad request in the REST error shape", ctx do
    path = "/runtime/v1/items/#{Ecto.UUID.generate()}/runner-token"

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{ctx.runtime}")
      |> put_req_header("content-type", "application/json")

    assert %{"errors" => %{"detail" => "Malformed request"}} =
             conn |> post(path, "{") |> json_response(400)

    assert %{"errors" => %{"request" => ["requires a JSON object"]}} =
             conn |> post(path, "") |> json_response(422)

    assert %{"errors" => %{"detail" => "Malformed request"}} =
             conn |> get("/runtime/v1/floors?after=%FF") |> json_response(400)
  end

  test "refuses a runtime token outside the Runtime API", ctx do
    detail =
      "Only a user can call this route. A Runner calls /runtime/v1/runner and /worker/v1, " <>
        "and the Runtime calls /runtime/v1."

    for {method, path} <- [
          {:get, "/floors"},
          {:get, "/extensions"},
          {:get, "/orders"}
        ] do
      assert %{"errors" => %{"detail" => ^detail}} =
               ctx.runtime |> request(method, path) |> json_response(403)
    end

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{ctx.runtime}")
      |> put_req_header("content-type", "application/json")
      |> post("/mcp", "{}")

    assert %{"errors" => %{"detail" => ^detail}} = json_response(conn, 403)
  end

  test "discovers Floors and launches a Work Item", ctx do
    subscribers = Matara.WorkSubscribers.start()
    %{owner: owner, runtime: runtime} = ctx
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Runtime walkthrough"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "build",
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

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => station})
    image = "example.com/runner:1"

    resource(owner, :patch, "/revisions/#{revision}", %{
      "runtime" => %{"docker" => %{"image" => image}}
    })

    %{"root_item_id" => item_id} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Launch",
        "request" => "Run the task.",
        "budget_nano" => 1_000
      })

    item = "/items/#{item_id}"
    %{"id" => other} = resource(owner, :post, "/floors", %{"name" => "Second Floor"})

    assert [%{"id" => ^floor}, %{"id" => ^other}] = runtime_resource(runtime, :get, "/floors")

    Matara.WorkSubscribers.settle(subscribers)
    response = runtime_request(runtime, :get, "/floors/#{floor}/runs")
    assert %{"data" => [row], "next_after" => nil} = json_response(response, 200)

    assert %{
             "work_item_id" => ^item_id,
             "supplying_station_id" => ^station,
             "station_name" => "build",
             "desired_state" => %{"run" => 0},
             "state" => nil,
             "image" => ^image,
             "profile" => %{"name" => "default", "harness_settings" => %{}}
           } = row

    assert_operation_response(response, "list_runs")

    for attrs <- [%{}, %{"run" => 0}, %{"run" => "1"}] do
      assert %{"errors" => %{"run" => [_]}} =
               runtime
               |> runtime_request(:post, item <> "/runner-token", attrs)
               |> json_response(422)
    end

    assert %{"data" => %{"token" => runner}} =
             runtime
             |> runtime_request(:post, item <> "/runner-token", %{"run" => 1})
             |> json_response(201)

    assert %{"state" => %{"run" => 1}} =
             runtime_resource(runtime, :put, item <> "/run/state", %{
               "value" => "running",
               "run" => 1
             })

    assert %{"heard" => %{"run" => 1}} =
             runtime_resource(runner, :put, "/runner/heartbeat", %{"run" => 1})

    assert runner
           |> runtime_request(:put, "/runner/heartbeat", %{"run" => 0})
           |> json_response(409)
  end

  defp launch_runner(ctx) do
    %{"id" => floor} = resource(ctx.owner, :post, "/floors", %{"name" => "Runner"})

    [%{"default_revision_id" => revision}] = runtime_resource(ctx.runtime, :get, "/floors")

    %{"data" => [%{"id" => group}]} =
      ctx.owner |> request(:get, "/revisions/#{revision}/groups") |> json_response(200)

    resource(ctx.owner, :post, "/revisions/#{revision}/stations", %{
      "group_id" => group,
      "name" => "lead"
    })

    %{"root_item_id" => item} =
      resource(ctx.owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Delivery",
        "request" => "Deliver",
        "budget_nano" => 100
      })

    %{"token" => runner} =
      runtime_resource(ctx.runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    %{item: item, runner: runner}
  end
end
