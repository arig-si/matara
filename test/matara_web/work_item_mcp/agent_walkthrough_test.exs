defmodule MataraWeb.WorkItemMcp.AgentWalkthroughTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [owner_fixture: 0, resource: 3, resource: 4]

  alias MataraWeb.WorkItemMcp.InProcess

  test "a Worker reads, commits, creates a child, asks a question and returns its result" do
    {_user, owner} = owner_fixture()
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
        "budget_nano" => 9_007_199_254_740_991
      })

    scope = worker_scope(item)
    assert {:ok, %{"tools" => tools}} = request(scope, "tools/list", %{})

    both_meanings = ~r/\bquestions? or (?:a )?directions?\b/i
    descriptions = Map.new(tools, &{&1["name"], &1["description"]})
    assert descriptions["ask"] =~ both_meanings
    assert descriptions["answer"] =~ both_meanings

    schemas = Map.new(tools, &{&1["name"], &1["inputSchema"]})

    assert schemas["create_work_item"]["properties"]["budget_nano"]["maximum"] ==
             9_007_199_254_740_991

    assert schemas["add_budget"]["properties"]["amount_nano"]["maximum"] == 9_007_199_254_740_991
    assert %{"required" => ["text"], "properties" => ask_fields} = schemas["ask"]
    assert Enum.sort(Map.keys(ask_fields)) == ~w(regarding text wait work_item_id)

    assert %{"required" => required, "properties" => answer_fields} = schemas["answer"]
    assert Enum.sort(required) == ~w(answer ask_id)
    assert Enum.sort(Map.keys(answer_fields)) == ~w(answer ask_id)

    assert Enum.sort(Enum.map(tools, & &1["name"])) ==
             ~w(accept add_budget amend_work_item answer ask budget cancel commit_work_item create_repository create_work_item decide get_work_plan inbox push_back reject repositories retry return_result stations upsert_work_plan web_fetch web_search work_item work_order)

    call = fn name, args, error? ->
      params = %{"name" => name, "arguments" => JSON.decode!(args)}
      assert {:ok, result} = request(scope, "tools/call", params)
      assert %{"isError" => ^error?, "content" => [%{"type" => "text", "text" => text}]} = result

      case result do
        %{"structuredContent" => structured} -> structured
        _ -> text
      end
    end

    assert %{"id" => ^order} = call.("work_order", "{}", false)

    assert %{"request" => "Deliver the change.", "budget_nano" => 9_007_199_254_740_991} =
             call.("work_item", "{}", false)

    assert %{"state" => "in_work"} =
             call.("commit_work_item", ~s({"understanding":"Ready"}), false)

    assert %{"code" => "rule"} = call.("commit_work_item", ~s({"understanding":"Again"}), true)

    child =
      ~s({"supplier":"build","title":"Child","request":"Build","acceptance":"Works","budget_nano":9007199254740990})

    assert %{"id" => child_id, "budget_nano" => 9_007_199_254_740_990} =
             call.("create_work_item", child, false)

    amount = ~s({"work_item_id":"#{child_id}","amount_nano":1})

    assert %{"budget_nano" => 9_007_199_254_740_991} =
             call.("add_budget", amount, false)

    assert %{"data" => [%{"name" => "build"}]} = call.("stations", "{}", false)
    assert %{"state" => "open"} = call.("ask", ~s({"text":"Is the result ready?"}), false)

    assert {:ok, %{id: ask_id}} =
             post_ask(worker_scope(child_id), child_id, %{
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

  defp request(scope, method, params),
    do: InProcess.handle_request(scope, %{"method" => method, "params" => params})
end
