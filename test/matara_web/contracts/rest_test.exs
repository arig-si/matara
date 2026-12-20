defmodule MataraWeb.Contracts.RestTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.WorkbenchProvidersFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Accounts
  alias Matara.WorkbenchProviders

  @refused "Only a user can call this route. A Runner calls /runtime/v1/runner and /worker/v1, " <>
             "and the Runtime calls /runtime/v1."

  test "serves its OpenAPI document without a token" do
    document = build_conn() |> get("/rest/v1/openapi.json") |> json_response(200)
    assert %{"openapi" => "3.0.0"} = document

    assert %{"type" => "http", "scheme" => "bearer"} =
             get_in(document, ["components", "securitySchemes", "bearer"])

    assert %{"delete" => %{"responses" => %{"200" => _, "401" => _, "404" => _}}} =
             document["paths"]["/rest/v1/tokens/{id}"]
  end

  test "malformed JSON receives the documented JSON error even without an Accept header" do
    response =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> post("/rest/v1/floors", "{")

    assert %{"errors" => %{"detail" => "Malformed request"}} = data = json_response(response, 400)

    spec = MataraWeb.Rest.ApiSpec.spec()
    schema = spec.paths["/rest/v1/floors"].post.responses[400].content["application/json"].schema
    assert {:ok, _} = OpenApiSpex.cast_value(data, schema, spec)
  end

  test "a malformed id receives the same 400 on Skill, File and Floor routes" do
    {_, token} = owner_fixture()

    for {method, path} <- [
          {:get, "/revisions/not-an-id/skills"},
          {:get, "/floors/not-an-id/files"},
          {:patch, "/floors/not-an-id"}
        ] do
      assert {400, _headers, body} =
               assert_error_sent(400, fn -> request(token, method, path, %{"name" => "x"}) end)

      assert %{"errors" => %{"detail" => "Bad Request"}} = JSON.decode!(body)
    end
  end

  test "invalid query encoding and unsupported Accept receive JSON errors" do
    {_, token} = owner_fixture()

    for headers <- [[], [{"accept", "*/*"}]] do
      response =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> merge_req_headers(headers)
        |> get("/rest/v1/floors?limit=%FF")

      assert %{"errors" => %{"detail" => "Malformed request"}} = json_response(response, 400)
    end

    response =
      build_conn()
      |> put_req_header("authorization", "Bearer #{token}")
      |> put_req_header("accept", "text/html")
      |> get("/rest/v1/floors")

    assert %{"errors" => %{"detail" => _}} = json_response(response, 406)
    assert_operation_response(response, "list_floors")
  end

  test "JSON request media types accept case and whitespace around parameters" do
    {_, token} = owner_fixture()

    for content_type <- ["Application/JSON", "application/json ; charset=utf-8"] do
      response =
        build_conn()
        |> put_req_header("authorization", "Bearer #{token}")
        |> put_req_header("content-type", content_type)
        |> post("/rest/v1/floors", JSON.encode!(%{"name" => content_type}))

      assert %{"data" => %{"name" => ^content_type}} = json_response(response, 201)
      assert_operation_response(response, "create_floor")
    end
  end

  describe "tokens" do
    setup do
      {user, owner} = owner_fixture()
      runtime = runtime_fixture(user)
      %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Refusals"})
      [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
      [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")

      %{"id" => station} =
        resource(owner, :post, "/revisions/#{revision}/stations", %{
          "group_id" => group,
          "name" => "lead"
        })

      resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => station})

      %{"root_item_id" => item} =
        resource(owner, :post, "/orders", %{
          "floor_id" => floor,
          "title" => "Refusal",
          "request" => "Build",
          "budget_nano" => 100
        })

      %{"token" => runner} =
        runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

      %{runner: runner, runtime: runtime, floor: floor, revision: revision, item: item}
    end

    test "a runner token and a Runtime token are refused on /rest/v1", ctx do
      for token <- [ctx.runner, ctx.runtime],
          {method, path} <- [
            {:get, "/floors"},
            {:get, "/orders"},
            {:get, "/extensions"},
            {:get, "/items/#{ctx.item}"},
            {:get, "/items/#{ctx.item}/transcript"},
            {:get, "/floors/#{ctx.floor}/files/#{String.duplicate("0", 64)}"},
            {:post, "/items/#{ctx.item}/actions/retry"},
            {:get, "/approval-requests"},
            {:get, "/approval-requests/#{Ecto.UUID.generate()}"},
            {:put, "/approval-requests/#{Ecto.UUID.generate()}/answer"},
            {:get, "/floors/#{ctx.floor}/secrets"},
            {:put, "/floors/#{ctx.floor}/secrets/crm-token"},
            {:delete, "/floors/#{ctx.floor}/secrets/crm-token"},
            {:get, "/revisions/#{ctx.revision}/secret-references"},
            {:get, "/revisions/#{ctx.revision}/extension-references"}
          ] do
        assert %{"errors" => %{"detail" => @refused}} =
                 token |> request(method, path) |> json_response(403)
      end
    end

    test "an unknown bearer token is refused on /rest/v1" do
      assert %{"errors" => %{"detail" => "Authentication required"}} =
               "invalid" |> request(:get, "/approval-requests") |> json_response(401)
    end

    test "a Workbench Provider token is refused on /rest/v1" do
      scope = Accounts.scope_for_user(user(:owner))
      provider = workbench_provider_fixture(scope)

      {:ok, %{token: token}} =
        WorkbenchProviders.create_workbench_provider_token(scope, provider, %{
          "name" => "home-gpu"
        })

      assert token |> request(:get, "/workbench-providers") |> json_response(401)
    end
  end
end
