defmodule MataraWeb.UserApiAuthTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures

  @refused "Only a user can call this route. A Runner calls /runtime/v1/runner and /worker/v1, " <>
             "and the Runtime calls /runtime/v1."

  setup do
    {user, owner} = owner_fixture()
    runtime = runtime_fixture(user)
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Refusals"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{"id" => station} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "lead"
      })

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => station})

    %{"root_item_id" => item} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Refusal",
        "request" => "Build",
        "budget_nano" => 100
      })

    %{"token" => runner} =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    %{runner: runner, runtime: runtime, floor: floor, item: item}
  end

  test "a runner token and a Runtime token are refused on /rest/v1", ctx do
    for token <- [ctx.runner, ctx.runtime],
        {method, path} <- [
          {:get, "/floors"},
          {:get, "/orders"},
          {:get, "/items/#{ctx.item}"},
          {:get, "/items/#{ctx.item}/transcript"},
          {:get, "/floors/#{ctx.floor}/files/#{String.duplicate("0", 64)}"},
          {:post, "/items/#{ctx.item}/actions/retry"},
          {:get, "/approval-requests"},
          {:get, "/approval-requests/#{Ecto.UUID.generate()}"},
          {:put, "/approval-requests/#{Ecto.UUID.generate()}/answer"}
        ] do
      assert %{"errors" => %{"detail" => @refused}} =
               token |> request(method, path) |> json_response(403)
    end
  end

  test "an unknown bearer token is refused on /rest/v1" do
    assert %{"errors" => %{"detail" => "Authentication required"}} =
             "invalid" |> request(:get, "/approval-requests") |> json_response(401)
  end

  test "a runner token and a Runtime token are refused on /mcp", ctx do
    for token <- [ctx.runner, ctx.runtime] do
      conn =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", "application/json")
        |> post("/mcp", "{}")

      assert %{"errors" => %{"detail" => @refused}} = json_response(conn, 403)
    end
  end
end
