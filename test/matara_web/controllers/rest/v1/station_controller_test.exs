defmodule MataraWeb.Rest.V1.StationControllerTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import OpenApiSpex.TestAssertions

  @identifier "com.example.tickets"
  @crm %{
    "name" => "crm",
    "url" => "http://host.docker.internal:8787/mcp",
    "headers" => %{"Authorization" => %{"secret" => "crm-token"}, "X-Tenant" => "acme"}
  }

  setup do
    {_user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "CRM Floor"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{
      owner: owner,
      path: "/revisions/#{revision}/stations",
      attrs: %{"name" => "sales", "group_id" => group, "profiles" => [profile("codex", true)]}
    }
  end

  test "user Station writes and lists include normalized declarations", ctx do
    root = request(ctx.owner, :post, ctx.path, ctx.attrs)
    assert %{"data" => %{"mcp_servers" => []}} = json_response(root, 201)

    headers = %{"X-Tenant" => "acme	west", "X-Empty" => ""}
    crm = %{@crm | "headers" => headers, "url" => @crm["url"] <> "?region=west%20coast"}
    attrs = Map.merge(ctx.attrs, %{"name" => "peer", "mcp_servers" => [crm]})
    response = request(ctx.owner, :post, ctx.path, attrs)
    assert %{"data" => %{"id" => peer, "mcp_servers" => [^crm]}} = json_response(response, 201)
    assert_operation_response(response, "create_station")

    list = request(ctx.owner, :get, ctx.path)

    assert %{"data" => [%{"mcp_servers" => [^crm]}, %{"mcp_servers" => []}]} =
             json_response(list, 200)

    assert_operation_response(list, "list_stations")

    assert %{"mcp_servers" => [^crm]} = resource(ctx.owner, :delete, "/stations/#{peer}")
  end

  test "Station setup and Extension data use the existing REST body limit", ctx do
    script = String.duplicate(" ", 100_001)
    extensions = %{@identifier => %{"value" => String.duplicate("x", 4_097)}}
    loaded = station(ctx, "clerk", extensions, script)
    preserved? = loaded["setup"] == script and loaded["extensions"] == extensions
    assert preserved?
  end

  test "renders errors when the MCP servers are invalid", ctx do
    response = request(ctx.owner, :post, ctx.path, Map.put(ctx.attrs, "mcp_servers", nil))
    assert %{"errors" => %{"mcp_servers" => [_]}} = json_response(response, 422)
  end

  defp station(ctx, name, extensions, setup) do
    attrs = Map.merge(ctx.attrs, %{"name" => name, "extensions" => extensions, "setup" => setup})
    resource(ctx.owner, :post, ctx.path, attrs)
  end

  defp profile(harness, recommended) do
    %{
      "name" => harness,
      "harness" => harness,
      "model" => "example",
      "when" => "By default",
      "recommended" => recommended
    }
  end
end
