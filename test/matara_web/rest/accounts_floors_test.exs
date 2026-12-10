defmodule MataraWeb.Rest.AccountsFloorsTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  test "the public OpenAPI document describes the scoped operations" do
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

  test "an Owner manages People and replaces all of a person's bearer credentials" do
    {%{id: owner_id}, owner} = owner_fixture()
    admin = person_token(person(:admin)).token
    email = "new-person@example.com"
    attrs = %{"email" => email, "role" => "member"}

    assert request(admin, :post, "/people", attrs) |> json_response(403)
    assert request(admin, :get, "/people") |> json_response(403)

    created = request(owner, :post, "/people", attrs)

    assert %{"data" => %{"id" => id, "email" => ^email, "role" => "member"} = person} =
             json_response(created, 201)

    assert_operation_response(created, "create_person")

    page = request(owner, :get, "/people?limit=1")

    assert %{"data" => [%{"id" => ^owner_id}], "next_after" => ^owner_id} =
             json_response(page, 200)

    assert_operation_response(page, "list_people")

    assert %{"data" => [%{"role" => "admin"}], "next_after" => cursor} =
             request(owner, :get, "/people?limit=1&after=#{owner_id}") |> json_response(200)

    assert %{"data" => [^person], "next_after" => nil} =
             request(owner, :get, "/people?limit=1&after=#{cursor}") |> json_response(200)

    detail = request(admin, :get, "/people/#{id}")
    assert %{"data" => ^person} = json_response(detail, 200)
    assert_operation_response(detail, "get_person")

    assert %{"role" => "viewer"} =
             resource(owner, :post, "/people", %{"email" => "viewer@example.com"})

    assert request(owner, :post, "/people", attrs) |> json_response(422)

    issue = %{"kind" => "person", "subject_id" => id}
    assert request(admin, :post, "/tokens", issue) |> json_response(403)

    issued = request(owner, :post, "/tokens", issue)
    assert %{"data" => %{"id" => previous_id, "token" => previous}} = json_response(issued, 201)
    assert_operation_response(issued, "issue_token")
    assert resource(previous, :get, "/people/#{id}") == person
    assert request(previous, :get, "/people/#{owner_id}") |> json_response(404)

    legacy = person_token(Matara.Accounts.get_user_by_email(email))
    :ok = Matara.Access.Tokens.subscribe(previous_id)
    :ok = Matara.Access.Tokens.subscribe(legacy.id)
    assert %{"token" => replacement} = resource(owner, :post, "/tokens", issue)
    assert_receive :token_revoked
    assert_receive :token_revoked
    assert resource(replacement, :get, "/people/#{id}") == person
    assert request(previous, :get, "/people/#{id}") |> json_response(401)
    assert request(legacy.token, :get, "/people/#{id}") |> json_response(401)
  end

  test "revocation requires an admin and exposes only token metadata" do
    {_, owner} = owner_fixture()
    viewer = person(:viewer)
    %{id: id, token: token} = person_token(viewer)

    assert request(token, :delete, "/tokens/#{id}") |> json_response(403)

    revoked = request(owner, :delete, "/tokens/#{id}")

    assert %{"data" => %{"id" => ^id, "kind" => "person", "subject_id" => subject_id}} =
             json_response(revoked, 200)

    assert subject_id == viewer.id
    assert_operation_response(revoked, "revoke_token")
    assert request(owner, :delete, "/tokens/#{id}") |> json_response(404)

    denied = request(token, :get, "/floors")
    assert get_resp_header(denied, "www-authenticate") == ["Bearer"]
    assert json_response(denied, 401)
    assert_operation_response(denied, "list_floors")
  end

  test "Floor station profiles validate native harness settings and name invalid fields" do
    {_, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Approval profiles"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")
    path = "/revisions/#{revision}/stations"

    profile = fn harness, settings ->
      %{
        "name" => String.replace(harness, "_", "-"),
        "model" => "example",
        "when" => "By default",
        "harness" => harness,
        "recommended" => harness == "codex",
        "harness_settings" => settings
      }
    end

    claude = %{
      "mode" => "default",
      "settings_json" => %{"permissions" => %{"allow" => ["mcp__matara__*"]}}
    }

    approvals = %{
      "default_tools_approval_mode" => "prompt",
      "tools" => %{"lookup" => %{"approval_mode" => "approve"}}
    }

    codex = %{
      "mode" => "permission-profile:container",
      "mcp_approvals" => %{"crm" => approvals}
    }

    attrs = fn profiles ->
      %{
        "group_id" => group,
        "name" => "build",
        "profiles" => profiles,
        "mcp_servers" => [%{"name" => "crm", "url" => "http://host.docker.internal:8787/mcp"}]
      }
    end

    for {harness, invalid, field} <- [
          {"claude_code", %{"mode" => "manual"}, "mode"},
          {"claude_code", %{"settings_json" => []}, "settings_json"},
          {"codex", %{"mode" => "default"}, "mode"},
          {"codex", %{"mcp_servers" => %{}}, "mcp_servers"},
          {"codex", %{"mcp_approvals" => %{"matara" => approvals}}, "mcp_approvals.matara"},
          {"codex", %{"mcp_approvals" => %{"undeclared" => approvals}},
           "mcp_approvals.undeclared"},
          {"codex", put_in(codex, ["mcp_approvals", "crm", "url"], "http://example.test"),
           "mcp_approvals.crm.url"},
          {"codex", put_in(codex, ["mcp_approvals", "crm", "tools", "lookup"], %{}),
           "mcp_approvals.crm.tools.lookup.approval_mode"},
          {"codex",
           put_in(codex, ["mcp_approvals", "crm", "tools", "lookup", "approval_mode"], "ask"),
           "mcp_approvals.crm.tools.lookup.approval_mode"}
        ] do
      response =
        request(
          owner,
          :post,
          path,
          attrs.([%{profile.(harness, invalid) | "recommended" => true}])
        )

      assert %{"errors" => %{"profiles" => [message]}} = json_response(response, 422)
      assert String.starts_with?(message, "harness_settings #{field} ")
    end

    assert %{"profiles" => profiles} =
             resource(
               owner,
               :post,
               path,
               attrs.([profile.("claude_code", claude), profile.("codex", codex)])
             )

    assert %{"claude_code" => ^claude, "codex" => ^codex} =
             Map.new(profiles, &{&1["harness"], &1["harness_settings"]})
  end

  test "an install-wide runtime discovers Floors and launches a Work Item" do
    projections = Matara.WorkProjections.start()
    {user, owner} = owner_fixture()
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

    runtime = runtime_fixture(user)

    %{"root_item_id" => item_id} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "Launch",
        "request" => "Run the task.",
        "budget_nano" => 1_000
      })

    item = "/items/#{item_id}"
    %{"id" => other} = resource(owner, :post, "/floors", %{"name" => "Second Floor"})

    assert [%{"id" => ^floor}, %{"id" => ^other}] = resource(runtime, :get, "/floors")

    Matara.WorkProjections.settle(projections)
    response = request(runtime, :get, "/floors/#{floor}/runs")
    assert %{"data" => [row], "next_after" => nil} = json_response(response, 200)

    assert %{
             "work_item_id" => ^item_id,
             "supplying_station_id" => ^station,
             "station_name" => "build",
             "wanted" => %{"run" => 0},
             "actual" => nil,
             "image" => ^image,
             "profile" => %{"name" => "default", "harness_settings" => %{}}
           } = row

    assert_operation_response(response, "list_runs")

    for attrs <- [%{}, %{"run" => 0}, %{"run" => "1"}] do
      assert %{"errors" => %{"run" => [_]}} =
               request(runtime, :post, item <> "/runner-token", attrs) |> json_response(422)
    end

    assert %{"data" => %{"token" => runner}} =
             request(runtime, :post, item <> "/runner-token", %{"run" => 1}) |> json_response(201)

    assert %{"actual" => %{"run" => 1}} =
             resource(runtime, :put, item <> "/actual", %{"value" => "running", "run" => 1})

    assert %{"heard" => %{"run" => 1}} =
             resource(runner, :put, item <> "/heartbeat", %{"run" => 1})

    assert request(runner, :put, item <> "/heartbeat", %{"run" => 0}) |> json_response(409)

    assert request(runtime, :get, item) |> json_response(404)
  end
end
