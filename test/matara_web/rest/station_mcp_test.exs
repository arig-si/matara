defmodule MataraWeb.Rest.StationMCPTest do
  use MataraWeb.ConnCase, async: true

  import Matara.AcceptanceFixtures
  import Matara.CrossContext, only: [authenticate_token: 1]
  import Matara.Revisions, only: [mcp_server_for_runner: 3]
  import OpenApiSpex.TestAssertions

  alias Matara.CrossContext
  alias Matara.Repo
  alias Matara.Revisions
  alias Matara.Revisions.Station

  @crm %{
    "name" => "crm",
    "url" => "http://host.docker.internal:8787/mcp",
    "headers" => %{"Authorization" => %{"secret" => "crm-token"}, "X-Tenant" => "acme"}
  }

  setup do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "CRM Floor"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{
      user: user,
      owner: owner,
      floor: floor,
      revision: revision,
      path: "/revisions/#{revision}/stations",
      attrs: %{"name" => "sales", "group_id" => group, "profiles" => [profile("codex", true)]}
    }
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

  test "frozen definitions fork in order with remapped roots and unchanged settings", ctx do
    second = %{"name" => "another", "url" => "https://example.test?first=1"}
    normalized = Map.put(second, "headers", %{})

    assert %{"id" => station, "mcp_servers" => [@crm, ^normalized]} =
             resource(
               ctx.owner,
               :post,
               ctx.path,
               Map.merge(ctx.attrs, %{
                 "mcp_servers" => [@crm, second],
                 "profiles" => [codex_profile()]
               })
             )

    other = put_in(@crm, ["headers", "X-Tenant"], %{"secret" => "crm-token"})
    extra = put_in(@crm, ["headers", "Authorization", "secret"], "crm-access")

    resource(
      ctx.owner,
      :post,
      ctx.path,
      Map.merge(ctx.attrs, %{
        "name" => "accounts",
        "mcp_servers" => [other, %{extra | "name" => "crm-alt"}]
      })
    )

    refs = [{"accounts", "crm-access"}, {"accounts", "crm-token"}, {"sales", "crm-token"}]
    assert {:ok, scope} = authenticate_token(ctx.owner)

    assert {:ok, %{revision_id: revision}} =
             Repo.transact(fn -> Revisions.freeze_for_order(scope, ctx.floor, ctx.revision) end)

    assert Revisions.mcp_secret_references(revision) == refs

    assert %{"errors" => %{"revision" => ["is frozen"]}} =
             ctx.owner
             |> request(:patch, "/stations/#{station}", %{"mcp_servers" => []})
             |> json_response(422)

    %{"id" => fork} = resource(ctx.owner, :post, "/revisions/#{revision}/fork")
    [%{"name" => "accounts"}, source] = resource(ctx.owner, :get, ctx.path)

    assert [%{"name" => "accounts"}, %{"id" => clone, "group_id" => clone_group} = copied] =
             resource(ctx.owner, :get, "/revisions/#{fork}/stations")

    assert clone != station
    assert clone_group != ctx.attrs["group_id"]

    assert [%{"id" => ^clone_group, "root_station_id" => ^clone}] =
             resource(ctx.owner, :get, "/revisions/#{fork}/groups")

    assert [%{"harness_settings" => %{"mode" => "agent"}}] = source["profiles"]

    assert Map.drop(copied, ~w(id group_id revision_id)) ==
             Map.drop(source, ~w(id group_id revision_id))

    assert [%{harness_settings: %{"mode" => "agent"}}] = Repo.get!(Station, clone).profiles
    assert Revisions.mcp_secret_references(fork) == refs
  end

  test "only the assigned agent view receives names, and the resolver is item-bound", ctx do
    crm = put_in(@crm, ["headers"], %{"X-Tenant" => "acme"})

    assert %{"id" => station} =
             resource(
               ctx.owner,
               :post,
               ctx.path,
               Map.merge(ctx.attrs, %{"mcp_servers" => [crm], "profiles" => [codex_profile()]})
             )

    peer =
      Map.merge(ctx.attrs, %{
        "name" => "peer",
        "prompt" => "Peer prompt",
        "setup" => "echo peer",
        "extensions" => %{"com.example.tickets" => %{"queue" => "peer"}},
        "mcp_servers" => [crm],
        "profiles" => [codex_profile()]
      })

    assert %{"id" => peer_id} = resource(ctx.owner, :post, ctx.path, peer)
    address = %{"address" => "http://127.0.0.1:1/api/"}
    resource(ctx.owner, :put, "/extensions/com.example.tickets", address)
    runtime = runtime_fixture(ctx.user)

    %{"root_item_id" => item} =
      resource(ctx.owner, :post, "/orders", %{
        "floor_id" => ctx.floor,
        "title" => "Startup",
        "request" => "Run the task.",
        "budget_nano" => 1_000
      })

    %{"token" => runner} =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    setup = resource(runner, :get, "/stations/#{station}/setup")
    refute Map.has_key?(setup, "mcp_servers")

    response = request(runner, :get, "/items/#{item}/agent")

    assert %{"data" => %{"station" => assigned, "profile" => profile, "stations" => [peer]}} =
             json_response(response, 200)

    assert_operation_response(response, "agent_view")
    assert [%{"name" => "crm"}] == assigned["mcp_servers"]
    assert %{"mode" => "agent"} == profile["harness_settings"]
    assert %{"name" => "peer"} = peer
    assert_hidden_peer(peer)

    topology = request(runner, :get, ctx.path)
    assert %{"data" => stations} = json_response(topology, 200)
    assert_operation_response(topology, "list_stations")
    assert Enum.sort(Enum.map(stations, & &1["id"])) == Enum.sort([station, peer_id])
    refute Enum.any?(stations, &Map.has_key?(&1, "mcp_servers"))
    assert_hidden_peer(Enum.find(stations, &(&1["id"] == peer_id)))

    assert {:ok, scope} = authenticate_token(runner)

    assert {:ok, %{floor_id: floor, url: url, headers: %{"X-Tenant" => "acme"}}} =
             mcp_server_for_runner(scope, item, "crm")

    assert floor == ctx.floor
    assert url == crm["url"]
    assert {:error, :not_found} = mcp_server_for_runner(scope, station, "crm")
    assert {:error, :not_found} = mcp_server_for_runner(scope, item, "unknown")
    assert {:ok, owner_scope} = authenticate_token(ctx.owner)
    assert {:error, :forbidden} = mcp_server_for_runner(owner_scope, item, "crm")

    assert {:ok, _} = CrossContext.revoke_token(owner_scope, scope.token_id)

    forward =
      build_conn()
      |> put_req_header("authorization", "Bearer #{runner}")
      |> get("/work_items/#{item}/mcp/crm")

    assert response(forward, 401)
  end

  test "stored unsupported settings prevent configuration use until explicitly replaced", ctx do
    profile = codex_profile()
    invalid = put_in(profile, ["harness_settings", "mcp_servers"], %{})
    attrs = Map.put(ctx.attrs, "profiles", [profile])

    %{"id" => station} = resource(ctx.owner, :post, ctx.path, attrs)

    assert_unsupported_setting(
      request(ctx.owner, :post, ctx.path, Map.put(attrs, "profiles", [invalid]))
    )

    store_settings(station, invalid["harness_settings"])

    assert_unsupported_setting(request(ctx.owner, :get, ctx.path))
    assert_unsupported_setting(request(ctx.owner, :post, "/revisions/#{ctx.revision}/fork"))
    assert_unsupported_setting(request(ctx.owner, :post, "/orders", order_attrs(ctx)))

    assert_unsupported_setting(
      request(ctx.owner, :patch, "/stations/#{station}", %{"title" => "Sales"})
    )

    assert [%{"id" => revision, "frozen" => false}] =
             resource(ctx.owner, :get, "/floors/#{ctx.floor}/revisions")

    assert revision == ctx.revision
    assert [%{harness_settings: %{"mcp_servers" => %{}}}] = Repo.get!(Station, station).profiles

    assert %{"profiles" => [%{"harness_settings" => %{"mode" => "agent"}}]} =
             resource(ctx.owner, :patch, "/stations/#{station}", %{"profiles" => [profile]})

    assert [%{"profiles" => [%{"harness_settings" => %{"mode" => "agent"}}]}] =
             resource(ctx.owner, :get, ctx.path)

    assert %{"number" => 2} = resource(ctx.owner, :post, "/revisions/#{ctx.revision}/fork")
    assert %{"root_item_id" => _} = resource(ctx.owner, :post, "/orders", order_attrs(ctx))
  end

  test "stored unsupported settings prevent previously submitted items from launching", ctx do
    projections = Matara.WorkProjections.start()

    %{"id" => station} =
      resource(ctx.owner, :post, ctx.path, Map.put(ctx.attrs, "profiles", [codex_profile()]))

    %{"root_item_id" => item} = resource(ctx.owner, :post, "/orders", order_attrs(ctx))
    runtime = runtime_fixture(ctx.user)

    %{"token" => runner} =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})

    store_settings(station, %{"mode" => "agent", "mcp_servers" => %{}})
    Matara.WorkProjections.settle(projections)

    response = runtime_request(runtime, :get, "/floors/#{ctx.floor}/runs")
    assert_unsupported_setting(response)
    assert_unsupported_setting(request(runner, :get, "/items/#{item}/agent"))
  end

  defp assert_unsupported_setting(conn) do
    assert %{"errors" => errors} = json_response(conn, 422)

    assert errors in [
             %{"profiles" => ["harness_settings mcp_servers is not a supported setting"]},
             %{"harness_settings" => ["mcp_servers is not a supported setting"]}
           ]
  end

  defp order_attrs(ctx) do
    %{
      "floor_id" => ctx.floor,
      "title" => "Startup",
      "request" => "Run the task.",
      "budget_nano" => 1_000
    }
  end

  defp store_settings(station, settings) do
    row = Repo.get!(Station, station)
    [profile] = row.profiles
    profile = Ecto.Changeset.change(profile, harness_settings: settings)

    row
    |> Ecto.Changeset.change()
    |> Ecto.Changeset.put_embed(:profiles, [profile])
    |> Repo.update!()
  end

  defp assert_hidden_peer(peer) do
    for key <- ["prompt", "setup", "extensions", "mcp_servers"],
        do: refute(Map.has_key?(peer, key))

    assert [profile] = peer["profiles"]
    refute Map.has_key?(profile, "harness_settings")
  end

  defp codex_profile,
    do: Map.put(profile("codex", true), "harness_settings", %{"mode" => "agent"})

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
