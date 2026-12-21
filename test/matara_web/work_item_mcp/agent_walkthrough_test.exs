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

  alias Matara.Work.Projections
  alias Matara.WorkSubscribers

  @protocol "2025-11-25"

  test "a runner reads, commits, creates a child, asks a question and returns its result" do
    WorkSubscribers.start_shared(Projections.Asks.projection())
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
    assert Enum.sort(Map.keys(ask_fields)) == ~w(item_id regarding text wait)

    assert %{"required" => ["ask_id", "answer"], "properties" => answer_fields} =
             schemas["answer"]

    assert Enum.sort(Map.keys(answer_fields)) == ~w(answer ask_id)

    assert Enum.sort(Enum.map(tools, & &1["name"])) ==
             ~w(accept add_budget amend_work_item answer ask budget cancel commit_work_item create_repository create_work_item inbox push_back reject repositories retry return_result stations work_item work_order)

    call = fn name, args, error? ->
      params = ~s({"name":"#{name}","arguments":#{args}})
      assert %{"result" => result} = conn |> rpc(path, "tools/call", params) |> json_response(200)
      assert %{"isError" => ^error?, "content" => [%{"type" => "text", "text" => text}]} = result
      text
    end

    refute call.("work_order", "{}", false) =~ "Acceptance:"
    work_item = call.("work_item", "{}", false)
    assert work_item =~ "Deliver the change."
    assert work_item =~ "Budget: $9223372036.85, spent: $0.00"
    assert call.("commit_work_item", ~s({"understanding":"Ready"}), false) =~ "Committed to"

    assert call.("commit_work_item", ~s({"understanding":"Again"}), true) ==
             "You can only commit on Work Item #{item} during handoff, and it is currently in_work."

    child =
      ~s({"supplier":"build","title":"Child","request":"Build","acceptance":"Works","budget":9007199254.74})

    created = call.("create_work_item", child, false)
    assert created =~ "with budget $9007199254.74"
    ["Created", "Work", "Item", child_id | _] = String.split(created)
    amount = ~s({"item_id":"#{child_id}","amount":3e-2})
    assert call.("add_budget", amount, false) =~ "Added $0.03"
    excess = ~s({"item_id":"#{child_id}","amount":0.030})
    assert call.("add_budget", excess, true) =~ "in dollars and cents"
    assert call.("ask", ~s({"text":"Is the result ready?"}), false) =~ "Sent Ask"

    worker_token =
      runtime_resource(runtime, :post, "/items/#{child_id}/runner-token", %{"run" => 1})["token"]

    assert {:ok, worker} = Matara.CrossContext.authenticate_token(worker_token)

    assert {:ok, %{id: ask_id}} =
             post_ask(worker, child_id, %{
               "text" => "Which branch?",
               "wait" => true
             })

    assert call.("answer", ~s({"question_id":"#{ask_id}","answer":"Main"}), true) ==
             "ask_id is required."

    assert call.("answer", ~s({"ask_id":"#{ask_id}","answer":"Main"}), false) ==
             "Answered Ask #{ask_id}. It is now answered."

    assert call.("repositories", "{}", false) == "Work Order #{order} has no Repositories."
    repo = ~s({"name":"empty","deliverable":true})

    assert call.("create_repository", repo, false) =~
             "Created Repository empty in Work Order #{order}"

    assert call.("create_repository", repo, true) ==
             "name is already in use by a Repository in this Work Order."

    assert call.("return_result", ~s({"result":"Ready"}), false) =~
             "Returned the result for Work Item"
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
