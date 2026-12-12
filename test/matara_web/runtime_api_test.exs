defmodule MataraWeb.RuntimeApiTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures

  @refused "Only the Runtime can call /runtime/v1."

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
