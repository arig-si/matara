defmodule MataraWeb.RuntimeApiTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  @refused "Only a Runtime Implementation can call this route."
  @runner_refused "Only the Runner of a Work Item can call /runtime/v1/runner."

  setup do
    {user, owner} = owner_fixture()
    %{owner: owner, runtime: runtime_fixture(user)}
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

    assert [%{"id" => ^floor, "default_revision_number" => 1}] =
             runtime_resource(ctx.runtime, :get, "/floors")
  end

  test "serves the Runner's routes only to a runner token", ctx do
    id = Ecto.UUID.generate()

    for {method, path} <- [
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

    assert %{"work_item_id" => ^item} =
             runtime_resource(runner, :put, "/runner/heartbeat", %{"run" => 1})

    assert runner |> runtime_request(:put, "/runner/parked") |> response(204)

    assert %{"data" => %{"work_item_id" => ^item}} =
             runner
             |> runtime_request(:post, "/runner/transcript", %{"turn" => 1, "jsonl" => "{}\n"})
             |> json_response(200)

    runtime_resource(ctx.runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    assert runner
           |> runtime_request(:put, "/runner/heartbeat", %{"run" => 1})
           |> json_response(401)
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
    detail = "Only users and runners can call this route. The Runtime calls /runtime/v1."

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
end
