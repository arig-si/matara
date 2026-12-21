defmodule MataraWeb.WorkItemMcp.AgentWalkthroughTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [
      owner_fixture: 0,
      resource: 3,
      resource: 4,
      runtime_fixture: 1,
      runtime_resource: 4
    ]

  @protocol "2025-11-25"

  test "a runner reads, commits, creates a child, asks a question and returns its result" do
    {user, owner} = owner_fixture()
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Agent walkthrough"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/station-groups")
    stations = "/revisions/#{revision}/stations"
    attrs = %{"group_id" => group, "prompt" => "Do the work."}
    %{"id" => lead} = resource(owner, :post, stations, Map.put(attrs, "name", "lead"))
    resource(owner, :post, stations, Map.put(attrs, "name", "build"))
    resource(owner, :patch, "/station-groups/#{group}", %{"root_station_id" => lead})

    %{"root_work_item_id" => item, "id" => order} =
      resource(owner, :post, "/orders", %{
        "floor_id" => floor,
        "title" => "MCP walkthrough",
        "request" => "Deliver the change.",
        "budget_nano" => 9_223_372_036_854_775_807
      })

    runtime = runtime_fixture(user)

    runner =
      runtime_resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})["token"]

    path = "/worker/v1/mcp"
    base = mcp_conn(runner)
    client = %{"name" => "walkthrough", "version" => "1"}
    init = %{"protocolVersion" => @protocol, "capabilities" => %{}, "clientInfo" => client}
    assert response(rpc(mcp_conn(owner), path, "initialize", init), 403)
    initialized = rpc(base, path, "initialize", init)
    assert [session] = get_resp_header(initialized, "mcp-session-id")
    assert %{"result" => info} = json_response(initialized, 200)
    assert info["protocolVersion"] == @protocol
    assert info["capabilities"] == %{"tools" => %{}}
    assert info["instructions"] =~ item

    conn =
      base
      |> put_req_header("mcp-session-id", session)
      |> put_req_header("mcp-protocol-version", @protocol)

    assert response(rpc(conn, path, "notifications/initialized", %{}), 202) == ""
    listed = rpc(conn, path, "tools/list", %{})
    assert %{"result" => %{"tools" => tools}} = json_response(listed, 200)

    both_meanings = ~r/\bquestions? or (?:a )?directions?\b/i
    descriptions = Map.new(tools, &{&1["name"], &1["description"]})
    assert descriptions["ask"] =~ both_meanings
    assert descriptions["answer"] =~ both_meanings
    assert info["instructions"] =~ both_meanings

    schemas = Map.new(tools, &{&1["name"], &1["inputSchema"]})
    assert %{"required" => ["text"], "properties" => ask_fields} = schemas["ask"]
    assert Enum.sort(Map.keys(ask_fields)) == ~w(regarding text wait work_item_id)

    assert %{"required" => required, "properties" => answer_fields} = schemas["answer"]
    assert Enum.sort(required) == ~w(answer ask_id)
    assert Enum.sort(Map.keys(answer_fields)) == ~w(answer ask_id)

    assert Enum.sort(Enum.map(tools, & &1["name"])) ==
             ~w(accept add_budget amend_work_item answer ask budget cancel commit_work_item create_repository create_work_item inbox push_back reject repositories retry return_result stations work_item work_order)

    call = fn name, args, error? ->
      params = ~s({"name":"#{name}","arguments":#{args}})
      assert %{"result" => result} = conn |> rpc(path, "tools/call", params) |> json_response(200)
      assert %{"isError" => ^error?, "content" => [%{"type" => "text", "text" => text}]} = result

      case result do
        %{"structuredContent" => structured} -> structured
        _ -> text
      end
    end

    assert %{"id" => ^order} = call.("work_order", "{}", false)

    assert %{"request" => "Deliver the change.", "budget_nano" => 9_223_372_036_854_775_807} =
             call.("work_item", "{}", false)

    assert %{"state" => "in_work"} =
             call.("commit_work_item", ~s({"understanding":"Ready"}), false)

    assert %{"code" => "rule"} = call.("commit_work_item", ~s({"understanding":"Again"}), true)

    child =
      ~s({"supplier":"build","title":"Child","request":"Build","acceptance":"Works","budget_nano":9007199254740991})

    assert %{"id" => child_id, "budget_nano" => 9_007_199_254_740_991} =
             call.("create_work_item", child, false)

    amount = ~s({"work_item_id":"#{child_id}","amount_nano":30000000})

    assert %{"budget_nano" => 9_007_199_284_740_991} =
             call.("add_budget", amount, false)

    assert %{"data" => [%{"name" => "build"}]} = call.("stations", "{}", false)
    assert %{"state" => "open"} = call.("ask", ~s({"text":"Is the result ready?"}), false)

    worker_token =
      runtime_resource(runtime, :post, "/items/#{child_id}/runner-token", %{"run" => 1})["token"]

    assert {:ok, worker} = Matara.CrossContext.authenticate_token(worker_token)

    assert {:ok, %{id: ask_id}} =
             post_ask(worker, child_id, %{
               "text" => "Which branch?",
               "wait" => true
             })

    assert %{"state" => "answered", "answer" => "Main"} =
             call.("answer", ~s({"ask_id":"#{ask_id}","answer":"Main"}), false)

    assert %{"data" => []} = call.("repositories", "{}", false)
    repo = ~s({"name":"empty","deliverable":true})

    assert %{"name" => "empty", "work_order_id" => ^order, "clone_url" => _} =
             call.("create_repository", repo, false)

    assert %{"code" => "invalid_input", "fields" => %{"name" => [_]}} =
             call.("create_repository", ~s({"name":"empty"}), true)

    assert %{"children" => [%{"id" => ^child_id}]} = call.("budget", "{}", false)
    assert %{"state" => "in_review"} = call.("return_result", ~s({"result":"Ready"}), false)
  end

  defp mcp_conn(token) do
    build_conn()
    |> put_req_header("authorization", "Bearer #{token}")
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
  end

  defp rpc(conn, path, method, params) do
    params = if is_binary(params), do: params, else: JSON.encode!(params)
    id = if method == "notifications/initialized", do: "", else: ~s("id":1,)
    body = ~s({#{id}"jsonrpc":"2.0","method":"#{method}","params":#{params}})
    post(conn, path, body)
  end
end
