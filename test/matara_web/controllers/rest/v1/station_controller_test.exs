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

  test "invalid declarations report the indexed field while omitting header values", ctx do
    for {servers, field} <- [
          {nil, "must be an array"},
          {[%{}], "[0].name"},
          {[%{@crm | "name" => "Matara"}], "[0].name"},
          {[%{@crm | "name" => "matara"}], "[0].name"},
          {[@crm, @crm], "[1].name"},
          {[%{@crm | "url" => "mailto:crm@example.test"}], "[0].url"},
          {[%{@crm | "url" => "https:///mcp"}], "[0].url"},
          {[%{@crm | "url" => "http://user@example.test/mcp"}], "[0].url"},
          {[%{@crm | "url" => "http://example.test/mcp#fragment"}], "[0].url"},
          {[%{@crm | "headers" => nil}], "[0].headers"},
          {[%{@crm | "headers" => %{"Content-Length" => "0"}}], "[0].headers"},
          {[%{@crm | "headers" => %{"MCP-Session-Id" => "value"}}], "[0].headers"},
          {[%{@crm | "headers" => %{"X Tenant" => "acme"}}], "[0].headers"},
          {[%{@crm | "headers" => %{"X-Tenant" => "acme", "x-tenant" => "other"}}],
           "[0].headers"},
          {[%{@crm | "headers" => %{"X-Tenant" => "sensitive\r\nvalue"}}],
           "[0].headers.X-Tenant"},
          {[%{@crm | "headers" => %{"X-Tenant" => "sensitive-é"}}], "[0].headers.X-Tenant"},
          {[%{@crm | "headers" => %{"X-Tenant" => " sensitive"}}], "[0].headers.X-Tenant"},
          {[%{@crm | "headers" => %{"Authorization" => %{"secret" => "bad Key"}}}],
           "[0].headers.Authorization"},
          {[
             %{
               @crm
               | "headers" => %{
                   "Authorization" => %{"secret" => "crm-token", "value" => "sensitive"}
                 }
             }
           ], "[0].headers.Authorization"}
        ] do
      response = request(ctx.owner, :post, ctx.path, Map.put(ctx.attrs, "mcp_servers", servers))
      assert %{"errors" => %{"mcp_servers" => messages}} = json_response(response, 422)
      assert Enum.any?(messages, &String.contains?(&1, field))
      refute response.resp_body =~ "sensitive"
    end
  end

  test "partial writes validate the final Profiles and declarations together", ctx do
    servers = [@crm]
    approvals = %{"mcp_approvals" => %{"crm" => %{"default_tools_approval_mode" => "prompt"}}}
    codex = Map.put(profile("codex", true), "harness_settings", approvals)
    claude = profile("claude-code", false)
    remote = profile("remote-acp", false)
    attrs = Map.merge(ctx.attrs, %{"mcp_servers" => servers, "profiles" => [codex, claude]})

    assert %{"id" => station, "mcp_servers" => ^servers} =
             resource(ctx.owner, :post, ctx.path, attrs)

    station_path = "/stations/#{station}"

    assert %{"mcp_servers" => ^servers} =
             resource(ctx.owner, :patch, station_path, %{"skills" => []})

    assert %{"errors" => %{"mcp_servers" => [message]}} =
             ctx.owner
             |> request(:patch, station_path, %{"profiles" => [codex, remote]})
             |> json_response(422)

    assert message =~ "remote-acp"

    assert %{"errors" => %{"profiles" => [message]}} =
             ctx.owner
             |> request(:patch, station_path, %{"mcp_servers" => []})
             |> json_response(422)

    assert message =~ "mcp_approvals.crm"

    assert %{"mcp_servers" => [], "profiles" => [%{"harness" => "remote-acp"}]} =
             resource(ctx.owner, :patch, station_path, %{
               "mcp_servers" => [],
               "profiles" => [%{remote | "recommended" => true}]
             })

    assert %{"errors" => %{"mcp_servers" => [_]}} =
             ctx.owner
             |> request(:patch, station_path, %{"mcp_servers" => servers})
             |> json_response(422)

    unknown = profile("other", true)

    assert %{"errors" => %{"mcp_servers" => [_]}} =
             ctx.owner
             |> request(:patch, station_path, %{
               "mcp_servers" => servers,
               "profiles" => [unknown]
             })
             |> json_response(422)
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
