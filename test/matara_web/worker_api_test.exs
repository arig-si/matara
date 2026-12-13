defmodule MataraWeb.WorkerApiTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  @refused "Only the Worker of a Work Item can call this route."
  @routes [
    {:post, "/worker/v1/spend"},
    {:get, "/worker/v1/attachments/#{String.duplicate("0", 64)}"},
    {:post, "/worker/v1/mcp"}
  ]

  setup do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Worker"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{"id" => lead} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "lead"
      })

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => lead})

    %{"root_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Spend",
        "request" => "Run the task.",
        "budget_nano" => 1_000
      })

    runtime = runtime_fixture(user)

    %{"token" => worker} =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    %{owner: owner, runtime: runtime, worker: worker, item: item}
  end

  test "only a Worker can call the Worker API", %{owner: owner, runtime: runtime} do
    for {method, path} <- @routes do
      for token <- [owner, runtime] do
        assert %{"errors" => %{"detail" => @refused}} =
                 token |> call(method, path) |> json_response(403)
      end

      assert "invalid" |> call(method, path) |> json_response(401)
    end
  end

  test "a Worker reports spend on the Work Item its token names", %{worker: worker, item: item} do
    conn = call(worker, :post, "/worker/v1/spend", %{"amount_nano" => 40})

    assert %{"data" => %{"id" => ^item, "amount_nano" => 40, "spent_nano" => 40}} =
             json_response(conn, 200)

    assert_operation_response(conn, "report_spend")
  end

  test "a Worker asking for a File that is no input of its item finds nothing", %{worker: worker} do
    digest = String.duplicate("0", 64)

    assert response(call(worker, :get, "/worker/v1/attachments/#{digest}"), 404)
  end

  test "the Worker API has its own OpenAPI document" do
    %{"paths" => paths} =
      build_conn() |> get("/worker/v1/openapi.json") |> json_response(200)

    assert Enum.sort(Map.keys(paths)) == ["/worker/v1/attachments/{sha256}", "/worker/v1/spend"]
  end

  defp call(token, method, path, body \\ %{}) do
    build_conn()
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put_req_header("authorization", "Bearer #{token}")
    |> dispatch(@endpoint, method, path, JSON.encode!(body))
  end
end
