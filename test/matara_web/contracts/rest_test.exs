defmodule MataraWeb.Contracts.RestTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.WorkbenchProvidersFixtures
  import OpenApiSpex.TestAssertions

  alias Matara.Access
  alias Matara.Access.Principal
  alias Matara.Accounts
  alias Matara.WorkbenchProviders

  test "serves its OpenAPI document without a token" do
    document = build_conn() |> get("/rest/v1/openapi.json") |> json_response(200)
    assert %{"openapi" => "3.0.0"} = document

    assert %{"type" => "http", "scheme" => "bearer"} =
             get_in(document, ["components", "securitySchemes", "bearer"])

    assert %{"delete" => %{"responses" => %{"200" => _, "401" => _, "404" => _}}} =
             document["paths"]["/rest/v1/tokens/{id}"]
  end

  test "OpenAPI limits monetary integers on requests and responses" do
    document = build_conn() |> get("/rest/v1/openapi.json") |> json_response(200)

    fields = fn path ->
      body = document["paths"][path]["post"]["requestBody"]
      body["content"]["application/json"]["schema"]["properties"]
    end

    assert_money(fields.("/rest/v1/orders")["budget_nano"], 1)

    assert_money(
      fields.("/rest/v1/items/{id}/change-budget")["delta_nano"],
      -9_007_199_254_740_991
    )

    for name <- ~w(ChildWorkItem WorkItem WorkItemDetail WorkItemListEntry) do
      properties = document["components"]["schemas"][name]["properties"]
      assert_money(properties["budget_nano"], 1)
      assert_money(properties["spent_nano"], 0)
      if name != "ChildWorkItem", do: assert_money(properties["own_spend_nano"], 0)
    end
  end

  defp assert_money(property, minimum) do
    assert %{"type" => "integer", "minimum" => ^minimum, "maximum" => 9_007_199_254_740_991} =
             property
  end

  test "refuses a Worker's token" do
    principal = %Principal{kind: "worker", id: "wi_1"}
    {:ok, %{token: token}} = Access.create_token(%{principal: principal})

    assert json_response(request(token, :get, "/floors"), 401)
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
    test "an unknown bearer token is refused on /rest/v1" do
      assert %{"errors" => %{"detail" => "Authentication required"}} =
               "invalid" |> request(:get, "/orders") |> json_response(401)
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
