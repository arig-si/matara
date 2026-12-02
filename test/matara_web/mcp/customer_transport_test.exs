defmodule MataraWeb.Mcp.CustomerTransportTest do
  use MataraWeb.ConnCase, async: false

  import Matara.AcceptanceFixtures,
    only: [person: 1, person_token: 1, request: 4, resource: 3, resource: 4, runtime_fixture: 1]

  @version "2026-07-28"
  @version_key "io.modelcontextprotocol/protocolVersion"
  @capabilities_key "io.modelcontextprotocol/clientCapabilities"
  @server_key "io.modelcontextprotocol/serverInfo"
  @tasks "io.modelcontextprotocol/tasks"
  @extensions %{"extensions" => %{@tasks => %{}}}
  @task_methods ~w(tasks/get tasks/update tasks/cancel)
  @accept "application/json, text/event-stream"
  @media_headers [{"content-type", "application/json"}, {"accept", @accept}]
  @tool_names ~w(accept_work_order add_budget amend_work_order answer cancel_work_order create_work_order get_work_order list_floors reject_work_order wait_on_work_order)
  @unknown_task "6d02ef79-eef0-457d-9784-460f20d57196"

  setup do
    owner = person(:owner)
    %{owner: owner, token: person_token(owner).token}
  end

  describe "transport binding" do
    test "checks Origin before method, authentication and parsing" do
      origin = @endpoint.url()

      for origins <- [["null"], ["not an origin"], ["https://wrong.example"], [origin, origin]],
          method <- [:post, :get, :delete] do
        conn = send_wire(method, "/mcp", "{", Enum.map(origins, &{"origin", &1}))
        assert response(conn, 403)
        assert get_resp_header(conn, "www-authenticate") == []
        assert get_resp_header(conn, "cache-control") == ["no-store"]
      end

      for method <- [:get, :delete] do
        conn = send_wire(method, "/mcp", "", [{"origin", origin}])
        assert response(conn, 405)
        assert get_resp_header(conn, "allow") == ["POST"]
      end
    end

    test "requires exactly one current Person bearer even on discovery and notifications", ctx do
      body = envelope("server/discover")
      headers = route("server/discover")
      runtime = runtime_fixture(ctx.owner)
      assert response(send_wire(:post, "/mcp", body, auth(runtime) ++ headers), 403)

      for auth_headers <- [[], auth("bad"), auth(ctx.token) ++ auth(ctx.token)] do
        conn = send_wire(:post, "/mcp", body, auth_headers ++ headers)
        assert response(conn, 401)
        assert get_resp_header(conn, "www-authenticate") == ["Bearer"]
        assert get_resp_header(conn, "cache-control") == ["no-store"]
      end

      revoked = person_token(person(:member))
      assert %{"id" => _} = resource(ctx.token, :delete, "/tokens/#{revoked.id}")
      assert response(rpc(revoked.token, "server/discover"), 401)

      notification = Map.delete(envelope("notifications/cancelled", %{"requestId" => 1}), "id")
      headers = route("notifications/cancelled")
      assert response(send_wire(:post, "/mcp", notification, headers), 401)

      assert response(send_wire(:post, "/mcp", notification, auth(ctx.token) ++ headers), 400) ==
               ""
    end

    test "customer discovery denies a genuine Runner token", ctx do
      runner = runner_token(ctx)
      assert response(rpc(runner, "server/discover"), 403)
    end

    test "requires both positive Accept offers and accepts media token case and repeated fields",
         %{token: token} do
      body = envelope("server/discover")
      headers = auth(token) ++ route("server/discover")

      for accept <- [
            [],
            ["application/json"],
            ["*/*"],
            ["application/json, text/event-stream;q=0"],
            ["application/json, text/event-stream;q=broken"]
          ] do
        modified = replace(headers, "accept", accept)
        assert response(send_wire(:post, "/mcp", body, modified), 406)
      end

      for content_type <- [[], ["text/plain"]] do
        modified = replace(headers, "content-type", content_type)
        assert response(send_wire(:post, "/mcp", body, modified), 415)
      end

      headers =
        headers
        |> replace("accept", ["Application/JSON", "TEXT/EVENT-STREAM;q=0.5"])
        |> replace("content-type", ["application/json; charset=utf-8"])

      assert %{"resultType" => "complete"} = result(send_wire(:post, "/mcp", body, headers))
    end

    test "limits the body and diagnoses malformed JSON, duplicates and invalid envelopes", %{
      token: token
    } do
      headers = auth(token) ++ route("server/discover")

      assert response(send_wire(:post, "/mcp", String.duplicate(" ", 1_048_577), headers), 413)
      assert_error(send_wire(:post, "/mcp", "{", headers), 400, -32700, :absent)
      assert_error(send_wire(:post, "/mcp", <<34, 255, 34>>, headers), 400, -32700, :absent)

      body = envelope("server/discover")

      for invalid <- [
            [],
            7,
            %{"jsonrpc" => "2.0", "result" => %{}},
            Map.delete(body, "id"),
            %{body | "id" => nil},
            %{body | "id" => true},
            %{body | "id" => 1.5}
          ] do
        assert_error(
          send_wire(:post, "/mcp", JSON.encode!(invalid), headers),
          400,
          -32600,
          :absent
        )
      end

      for invalid <- [%{body | "jsonrpc" => "1.0"}, %{body | "method" => 4}] do
        assert_error(send_wire(:post, "/mcp", invalid, headers), 400, -32600, 1)
      end

      # Ambiguous duplicate keys must be rejected before dispatch. The duplicate
      # name is in params to catch parsers that only check top-level keys.
      duplicate =
        ~s({"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_floors","name":"wait_on_work_order"}})

      res =
        send_wire(
          :post,
          "/mcp",
          duplicate,
          auth(token) ++ route("tools/call", name: "list_floors")
        )

      assert %{"error" => %{"code" => code}} = json_response(res, 400)
      assert code in [-32700, -32600]
    end

    test "accepts exact integral JSON-RPC numbers without rounding fractional ones", %{
      token: token
    } do
      method = "server/discover"
      headers = auth(token) ++ route(method)
      body = envelope(method, %{}, id: "wire-id")
      body = put_in(body, ["params", "_meta", "progressToken"], "wire-progress")
      encoded = JSON.encode!(body)

      for {id, expected} <- [
            {"1.0", 1},
            {"2e0", 2},
            {"9.007199254740993e15", 9_007_199_254_740_993}
          ] do
        raw =
          encoded
          |> String.replace(~s("wire-id"), id)
          |> String.replace(~s("wire-progress"), "100e-2")

        assert %{"resultType" => "complete"} =
                 result(send_wire(:post, "/mcp", raw, headers), expected)
      end

      for id <- ["1.00000000000000000000000000000000001", "1e999999999999999999"] do
        raw = String.replace(encoded, ~s("wire-id"), id)
        assert_error(send_wire(:post, "/mcp", raw, headers), 400, -32600, :absent)
      end

      raw = String.replace(encoded, ~s("wire-progress"), "1e-999999999999999999")
      assert_error(send_wire(:post, "/mcp", raw, headers), 400, -32602, "wire-id")
    end

    test "checks routing source fields, singleton mirrors and supported version in that order", %{
      token: token
    } do
      body = envelope("server/discover")
      headers = auth(token) ++ route("server/discover")

      for {header, wrong} <- [
            {"mcp-method", "Server/Discover"},
            {"mcp-protocol-version", "2025-11-25"}
          ] do
        original = elem(List.keyfind!(headers, header, 0), 1)

        for values <- [[], [original, original], [wrong]] do
          assert_error(
            send_wire(:post, "/mcp", body, replace(headers, header, values)),
            400,
            -32020,
            1
          )
        end
      end

      for meta <- [
            nil,
            %{},
            %{@version_key => @version},
            %{@version_key => @version, @capabilities_key => []}
          ] do
        invalid = put_in(body, ["params", "_meta"], meta)

        assert_error(
          send_wire(
            :post,
            "/mcp",
            invalid,
            auth(token) ++ @media_headers
          ),
          400,
          -32602,
          1
        )
      end

      legacy = %{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{"protocolVersion" => "2025-11-25"}
      }

      conn =
        send_wire(
          :post,
          "/mcp",
          legacy,
          auth(token) ++ @media_headers
        )

      assert_error(conn, 400, -32602, 1)
      assert conn.resp_body =~ @version

      version = "2025-11-25"
      conn = rpc(token, "server/discover", %{}, version: version)

      assert %{"data" => %{"supported" => [@version], "requested" => ^version}} =
               assert_error(conn, 400, -32022, 1)
    end

    test "validates required names even on undispatched methods and decodes a sentinel exactly once",
         %{token: token} do
      for {method, key} <-
            [{"tools/call", "name"}, {"resources/read", "uri"}, {"prompts/get", "name"}] ++
              Enum.map(@task_methods, &{&1, "taskId"}) do
        assert_error(rpc(token, method, %{key => 7}), 400, -32602, 1)

        for name_headers <- [
              [],
              [@unknown_task, @unknown_task],
              ["wrong"],
              ["=?base64?%%%?="],
              ["x\u007f"]
            ] do
          headers = replace(route(method), "mcp-name", name_headers)

          conn =
            send_wire(
              :post,
              "/mcp",
              envelope(method, %{key => @unknown_task}),
              auth(token) ++ headers
            )

          assert_error(conn, 400, -32020, 1)
        end
      end

      for name <- ["été", " prompt ", "=?base64?eA==?="] do
        encoded = "=?base64?" <> Base.encode64(name) <> "?="
        assert_error(rpc(token, "prompts/get", %{"name" => name}, name: encoded), 404, -32601, 1)
      end
    end

    test "requires Tasks capability per request and rejects legacy methods and unsolicited requestState",
         %{token: token} do
      for {method, params, name} <- [
            {"tools/call", %{"name" => "wait_on_work_order", "task" => %{"ttl" => 1}},
             "wait_on_work_order"},
            {"subscriptions/listen", %{"notifications" => %{"taskIds" => [@unknown_task]}}, nil}
            | Enum.map(@task_methods, &{&1, task_params(&1, @unknown_task), @unknown_task})
          ] do
        assert_missing_tasks(rpc(token, method, params, name: name))
      end

      for method <- ~w(tasks/list tasks/result initialize subscriptions/listen) do
        params =
          if method == "subscriptions/listen",
            do: %{"notifications" => %{"taskIds" => [@unknown_task]}},
            else: %{}

        assert_error(rpc(token, method, params, capabilities: @extensions), 404, -32601, 1)
      end

      assert_error(
        rpc(token, "tasks/get", %{"taskId" => @unknown_task},
          name: @unknown_task,
          capabilities: %{"extensions" => %{@tasks => true}}
        ),
        400,
        -32602,
        1
      )

      assert_error(
        rpc(token, "tools/call", %{"name" => "list_floors", "requestState" => "unsolicited"},
          name: "list_floors"
        ),
        400,
        -32602,
        1
      )

      for responses <- [nil, [], %{"unrecognized" => %{"resultType" => "complete"}}] do
        params = %{"taskId" => @unknown_task, "inputResponses" => responses}

        assert_error(
          rpc(token, "tasks/update", params, name: @unknown_task, capabilities: @extensions),
          400,
          -32602,
          1
        )
        |> refute_unknown_task()
      end
    end

    test "discovers the pinned revision without sessions or an initialize exchange", %{
      token: token
    } do
      id = "discover-01"

      headers =
        auth(token) ++
          route("server/discover") ++
          [{"mcp-session-id", "arbitrary"}, {"last-event-id", "123"}, {"origin", @endpoint.url()}]

      conn =
        send_wire(
          :post,
          "/mcp?method=initialize",
          envelope("server/discover", %{}, id: id),
          headers
        )

      # Core 2026-07-28 DiscoverResult, plus the Engine's private cache policy.
      assert %{
               "resultType" => "complete",
               "supportedVersions" => [@version],
               "capabilities" => %{"tools" => %{}, "extensions" => %{@tasks => %{}}},
               "cacheScope" => "private",
               "ttlMs" => 0
             } = discovery = result(conn, id)

      assert discovery["capabilities"] == %{"tools" => %{}, "extensions" => %{@tasks => %{}}}
      assert get_resp_header(conn, "mcp-session-id") == []
    end
  end

  describe "catalog and Tasks integration" do
    test "a fresh caller gets an inline tool result with or without Tasks, and discovers ten guides",
         ctx do
      fixture = order_fixture(ctx.token)
      expected_floor = fixture["floor_id"]

      for caps <- [%{}, @extensions] do
        conn = call(ctx.token, "list_floors", %{}, capabilities: caps, id: 9_007_199_254_740_993)

        assert %{"data" => floors, "next_after" => nil} =
                 conn |> result(9_007_199_254_740_993) |> payload()

        assert Enum.any?(floors, &match?(%{"id" => ^expected_floor, "name" => "Wire floor"}, &1))
      end

      assert %{
               "resultType" => "complete",
               "cacheScope" => "private",
               "ttlMs" => 0,
               "tools" => tools
             } = listed = result(rpc(ctx.token, "tools/list"))

      refute Map.has_key?(listed, "nextCursor")
      assert Enum.map(tools, & &1["name"]) == @tool_names

      for tool <- tools do
        assert %{
                 "description" => description,
                 "inputSchema" => %{"type" => "object", "properties" => properties}
               } = tool

        assert String.trim(description) != ""
        assert is_map(properties)
        refute is_map(tool["execution"]) and Map.has_key?(tool["execution"], "taskSupport")
      end

      guides = Map.new(tools, &{&1["name"], &1["description"]})
      assert guides["list_floors"] =~ "floor_id"
      assert guides["create_work_order"] =~ "work_order_id"
      assert guides["get_work_order"] =~ "root.result"
      assert guides["wait_on_work_order"] =~ "Tasks"
      assert guides["wait_on_work_order"] =~ "tasks/get"
      assert guides["wait_on_work_order"] =~ "tasks/cancel"
      assert guides["wait_on_work_order"] =~ ~r/24 hours|retention|retained/i

      assert_error(rpc(ctx.token, "tools/list", %{"cursor" => "page2"}), 400, -32602, 1)
      assert_error(call(ctx.token, "ordinary_unknown", %{}), 400, -32602, 1)
    end

    test "exact integer tool arguments round trip and malformed admission does not mutate the order",
         ctx do
      order = order_fixture(ctx.token)
      floor = order["floor_id"]
      budget = 9_007_199_254_740_993

      create = %{
        "floor_id" => floor,
        "title" => "Exact budget",
        "request" => "Wire decimal test",
        "budget_nano" => budget
      }

      assert %{"id" => created, "budget_nano" => ^budget} =
               ctx.token |> call("create_work_order", create) |> result() |> payload()

      assert resource(ctx.token, :get, "/orders/#{created}")["budget_nano"] == budget

      for {title, numeric_token} <- [
            {"Fractional", "9007199254740993.0000001"},
            {"Exponent", "90071992547409930e-1"}
          ] do
        body =
          envelope("tools/call", %{
            "name" => "create_work_order",
            "arguments" => %{create | "title" => title, "budget_nano" => "replace-number"}
          })

        raw = body |> JSON.encode!() |> String.replace(~s("replace-number"), numeric_token)
        headers = auth(ctx.token) ++ route("tools/call", name: "create_work_order")
        assert_tool_error(result(send_wire(:post, "/mcp", raw, headers)), "budget_nano")
      end

      order_id = order["id"]
      params = %{"name" => "cancel_work_order", "arguments" => %{"work_order_id" => order_id}}
      body = envelope("tools/call", params)
      headers = auth(ctx.token) ++ route("tools/call", name: "get_work_order")
      assert_error(send_wire(:post, "/mcp", body, headers), 400, -32020, 1)

      headers = auth(ctx.token) ++ route("tools/call", name: "cancel_work_order")

      assert_error(
        send_wire(:post, "/mcp", Map.delete(body, "id"), headers),
        400,
        -32600,
        :absent
      )

      assert resource(ctx.token, :get, "/orders/#{order_id}")["state"] == "in_handoff"

      refute Enum.any?(
               resource(ctx.token, :get, "/orders"),
               &(&1["title"] in ["Fractional", "Exponent"])
             )
    end

    test "rejects malformed tool input responses before a write and ignores valid responses",
         ctx do
      %{"floor_id" => floor} = order_fixture(ctx.token)
      before = resource(ctx.token, :get, "/orders")
      tool = "create_work_order"
      headers = auth(ctx.token) ++ route("tools/call", name: tool)

      params = %{
        "name" => tool,
        "arguments" => %{
          "floor_id" => floor,
          "title" => "Wire input responses",
          "request" => "Check a write.",
          "budget_nano" => 100
        },
        "inputResponses" => %{
          "unused" => %{
            "model" => "example",
            "role" => "assistant",
            "content" => %{
              "type" => "text",
              "text" => "Ignored",
              "annotations" => %{"priority" => "wire-priority"}
            }
          }
        }
      }

      encoded = JSON.encode!(envelope("tools/call", params))

      for priority <- [
            "1.00000000000000000000000000000000001",
            "-1e-999999999999999999",
            "1e999999999999999999"
          ] do
        raw = String.replace(encoded, ~s("wire-priority"), priority)
        assert_error(send_wire(:post, "/mcp", raw, headers), 400, -32602, 1)
      end

      assert resource(ctx.token, :get, "/orders") == before

      raw = String.replace(encoded, ~s("wire-priority"), "0.99999999999999999999999999999999999")
      assert %{"id" => id} = send_wire(:post, "/mcp", raw, headers) |> result() |> payload()
      assert resource(ctx.token, :get, "/orders/#{id}")["title"] == "Wire input responses"
      assert length(resource(ctx.token, :get, "/orders")) == length(before) + 1
    end

    test "working receipt is flat, polls are stateless, updates are inert and cancellation only stops the wait",
         ctx do
      %{"id" => order_id} = order_fixture(ctx.token)
      receipt = wait_start(ctx.token, order_id)
      task_id = assert_task(receipt, "task", "working")
      assert receipt["pollIntervalMs"] == 2000
      working = ctx.token |> task_rpc("tasks/get", task_id) |> result()
      assert assert_task(working, "complete", "working") == task_id
      fields = ~w(taskId status createdAt lastUpdatedAt ttlMs pollIntervalMs)
      assert Map.take(receipt, fields) == Map.take(working, fields)

      # A successful opt-in cannot make a later request capable.
      for method <- @task_methods do
        params = task_params(method, task_id)
        assert_missing_tasks(rpc(ctx.token, method, params, name: task_id))
      end

      assert_missing_tasks(call(ctx.token, "wait_on_work_order", %{"work_order_id" => order_id}))

      for responses <- [%{}, %{"unused" => %{"resultType" => "complete", "action" => "decline"}}] do
        assert_ack(ctx.token |> task_rpc("tasks/update", task_id, responses) |> result())
      end

      assert result(task_rpc(ctx.token, "tasks/get", task_id)) == working

      assert_ack(ctx.token |> task_rpc("tasks/cancel", task_id) |> result())
      cancelled = ctx.token |> task_rpc("tasks/get", task_id) |> result()
      assert assert_task(cancelled, "complete", "cancelled") == task_id
      assert cancelled["createdAt"] == working["createdAt"]

      assert DateTime.compare(utc!(cancelled["lastUpdatedAt"]), utc!(working["lastUpdatedAt"])) ==
               :gt

      assert_ack(ctx.token |> task_rpc("tasks/cancel", task_id) |> result())
      assert result(task_rpc(ctx.token, "tasks/get", task_id)) == cancelled
      assert resource(ctx.token, :get, "/orders/#{order_id}")["state"] == "in_handoff"
    end

    test "immediate completion is still a receipt, with the full frozen CallToolResult available through tasks/get",
         ctx do
      %{"id" => id, "root_item_id" => root} = order_fixture(ctx.token)

      assert %{"state" => "cancelled"} =
               resource(ctx.token, :post, "/items/#{root}/actions/cancel")

      receipt = wait_start(ctx.token, id)
      task_id = assert_task(receipt, "task", "completed")
      completed = ctx.token |> task_rpc("tasks/get", task_id) |> result()
      assert assert_task(completed, "complete", "completed") == task_id

      assert payload(completed["result"]) == %{
               "work_order_id" => id,
               "root_item_id" => root,
               "state" => "cancelled",
               "reason" => "state_change",
               "signal" => %{
                 "kind" => "root_state",
                 "state" => "cancelled",
                 "work_item_id" => root
               }
             }

      assert_ack(ctx.token |> task_rpc("tasks/update", task_id) |> result())
      assert_ack(ctx.token |> task_rpc("tasks/cancel", task_id) |> result())
      assert result(task_rpc(ctx.token, "tasks/get", task_id)) == completed
    end

    test "a replacement bearer for the same Person can collect an authorized completed result",
         ctx do
      user = person(:member)
      original = person_token(user)
      %{"id" => id, "root_item_id" => root} = order_fixture(ctx.token, original.token)
      resource(ctx.token, :post, "/items/#{root}/actions/cancel")

      task_id = assert_task(wait_start(original.token, id), "task", "completed")
      completed = result(task_rpc(original.token, "tasks/get", task_id))
      resource(ctx.token, :delete, "/tokens/#{original.id}")
      assert response(task_rpc(original.token, "tasks/get", task_id), 401)

      replacement = person_token(user).token
      assert result(task_rpc(replacement, "tasks/get", task_id)) == completed
    end

    test "update cannot answer the real Question carried in a retained completed result", ctx do
      %{"id" => order_id, "root_item_id" => root} = order_fixture(ctx.token)
      assert {:ok, runner} = Matara.Accounts.authenticate_token(runner_token(ctx, root))
      assert {:ok, question} = Matara.Work.ask_question(runner, root, %{"text" => "Which input?"})
      question_id = question.id

      task_id = assert_task(wait_start(ctx.token, order_id), "task", "completed")
      completed = result(task_rpc(ctx.token, "tasks/get", task_id))

      assert %{
               "reason" => "needs_you",
               "signal" => %{"question_id" => ^question_id, "text" => "Which input?"}
             } =
               payload(completed["result"])

      responses = %{
        question_id => %{"action" => "accept", "content" => %{"answer" => "The brief."}}
      }

      assert_ack(result(task_rpc(ctx.token, "tasks/update", task_id, responses)))
      assert result(task_rpc(ctx.token, "tasks/get", task_id)) == completed

      assert Enum.any?(
               resource(ctx.token, :get, "/orders/#{order_id}/questions?state=open"),
               &match?(%{"id" => ^question_id}, &1)
             )
    end

    test "get nests completed tool errors and failed RPC errors as different v2 variants", ctx do
      %{"id" => order_id} = order_fixture(ctx.token)

      tool_error = %{
        "resultType" => "complete",
        "isError" => true,
        "content" => [%{"type" => "text", "text" => "Work Order access changed."}]
      }

      rpc_error = %{
        "code" => -32603,
        "message" => "Internal error",
        "data" => %{"detail" => "execution failed"}
      }

      for {status, stored_tool, stored_rpc} <- [
            {"completed", tool_error, nil},
            {"failed", nil, rpc_error}
          ] do
        task_id = assert_task(wait_start(ctx.token, order_id), "task", "working")

        # Seed the persisted terminal facts to exercise wire rendering without a worker race.
        assert %{num_rows: 1} =
                 Matara.Repo.query!(
                   """
                   UPDATE customer_mcp_tasks
                   SET status = $2, tool_result = $3, rpc_error = $4, last_updated_at = created_at + interval '1 microsecond'
                   WHERE id = $1::text::uuid AND status = 'working'
                   """,
                   [task_id, status, stored_tool, stored_rpc]
                 )

        snapshot = result(task_rpc(ctx.token, "tasks/get", task_id))
        assert assert_task(snapshot, "complete", status) == task_id

        case status do
          "completed" ->
            assert_tool_error(snapshot["result"], nil)
            assert Map.take(snapshot["result"], Map.keys(tool_error)) == tool_error

          "failed" ->
            assert snapshot["error"] == rpc_error
            assert is_binary(snapshot["statusMessage"]) and snapshot["statusMessage"] != ""
        end

        assert result(task_rpc(ctx.token, "tasks/get", task_id)) == snapshot
      end
    end

    test "real task IDs are private even to Owners who can read and Members who can change the Work Order",
         ctx do
      user = person(:member)
      creator = person_token(user).token
      viewer = person_token(person(:viewer)).token
      peer = person_token(person(:member)).token
      %{"id" => id, "root_item_id" => root} = order_fixture(ctx.token, creator)

      receipt = wait_start(creator, id)
      task_id = assert_task(receipt, "task", "working")

      for other <- [viewer, peer, ctx.token] do
        rest = resource(other, :get, "/orders/#{id}")
        read = other |> call("get_work_order", %{"work_order_id" => id}) |> result() |> payload()

        assert Map.take(read, ~w(id title root_item_id state submitted_by)) ==
                 Map.take(rest, ~w(id title root_item_id state submitted_by))

        assert read["work_order_id"] == id

        for method <- @task_methods do
          unknown = assert_error(task_rpc(other, method, @unknown_task), 400, -32602, 1)
          assert unknown["message"] =~ "Unknown task"
          assert assert_error(task_rpc(other, method, task_id), 400, -32602, 1) == unknown
        end
      end

      assert response(request(viewer, :post, "/items/#{root}/actions/cancel", %{}), 403)

      assert_tool_error(
        viewer |> call("cancel_work_order", %{"work_order_id" => id}) |> result(),
        nil
      )

      assert %{"status" => "working"} = result(task_rpc(creator, "tasks/get", task_id))

      assert %{"state" => "cancelled"} =
               peer
               |> call("cancel_work_order", %{"work_order_id" => id})
               |> result()
               |> payload()

      assert resource(peer, :get, "/orders/#{id}")["state"] == "cancelled"
    end
  end

  test "the Runner route still accepts legacy initialize and issues a session", ctx do
    %{"root_item_id" => item} = order_fixture(ctx.token)
    runner = runner_token(ctx, item)

    init = %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "initialize",
      "params" => %{
        "protocolVersion" => "2025-11-25",
        "capabilities" => %{},
        "clientInfo" => %{"name" => "wire-regression", "version" => "1"}
      }
    }

    legacy =
      send_wire(
        :post,
        "/work_items/#{item}/mcp",
        init,
        auth(runner) ++ [{"accept", "application/json"}, {"content-type", "application/json"}]
      )

    assert %{"result" => %{"protocolVersion" => "2025-11-25", "instructions" => instructions}} =
             json_response(legacy, 200)

    assert instructions =~ item
    assert [session] = get_resp_header(legacy, "mcp-session-id")
    assert byte_size(session) > 0
  end

  defp runner_token(ctx) do
    %{"root_item_id" => item} = order_fixture(ctx.token)
    runner_token(ctx, item)
  end

  defp runner_token(ctx, item) do
    runtime = runtime_fixture(ctx.owner)
    resource(runtime, :post, "/items/#{item}/runner-token", %{"run" => 1})["token"]
  end

  defp envelope(method, params \\ %{}, opts \\ []) do
    meta = %{
      @version_key => opts[:version] || @version,
      @capabilities_key => opts[:capabilities] || %{}
    }

    %{
      "jsonrpc" => "2.0",
      "method" => method,
      "id" => Keyword.get(opts, :id, 1),
      "params" => Map.put(params, "_meta", meta)
    }
  end

  defp route(method, opts \\ []) do
    headers = [
      {"content-type", "application/json"},
      {"accept", @accept},
      {"mcp-protocol-version", opts[:version] || @version},
      {"mcp-method", method}
    ]

    replace(@media_headers ++ headers, "mcp-name", List.wrap(opts[:name]))
  end

  defp replace(headers, name, values) do
    Enum.reject(headers, &(elem(&1, 0) == name)) ++ Enum.map(values, &{name, &1})
  end

  defp auth(token), do: [{"authorization", "Bearer " <> token}]

  defp send_wire(method, path, body, headers) do
    # Set req_headers directly to preserve duplicates. Phoenix's put_req_header
    # replaces a header of the same name.
    raw_body = if is_binary(body), do: body, else: JSON.encode!(body)
    conn = Plug.Test.conn(method, path, raw_body)
    @endpoint.call(%{conn | req_headers: headers}, @endpoint.init([]))
  end

  defp rpc(token, method, params \\ %{}, opts \\ []) do
    send_wire(:post, "/mcp", envelope(method, params, opts), auth(token) ++ route(method, opts))
  end

  defp call(token, name, arguments, opts \\ []) do
    rpc(
      token,
      "tools/call",
      %{"name" => name, "arguments" => arguments},
      Keyword.put(opts, :name, name)
    )
  end

  defp task_params(method, id, responses \\ %{})

  defp task_params("tasks/update", id, responses),
    do: %{"taskId" => id, "inputResponses" => responses}

  defp task_params(_method, id, _responses), do: %{"taskId" => id}

  defp task_rpc(token, method, id, responses \\ %{}) do
    rpc(token, method, task_params(method, id, responses), name: id, capabilities: @extensions)
  end

  defp wait_start(token, id) do
    result(
      call(token, "wait_on_work_order", %{"work_order_id" => id, "timeout_seconds" => 300},
        capabilities: @extensions
      )
    )
  end

  defp result(conn, id \\ 1) do
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert %{"jsonrpc" => "2.0", "id" => ^id, "result" => %{} = result} = json_response(conn, 200)
    assert %{"_meta" => %{@server_key => %{"name" => "matara", "version" => version}}} = result
    assert version == to_string(Application.spec(:matara, :vsn))
    result
  end

  defp assert_error(conn, status, code, id) do
    assert %{"jsonrpc" => "2.0", "error" => %{"code" => ^code, "message" => message} = error} =
             body = json_response(conn, status)

    assert is_binary(message) and message != ""
    assert Map.get(body, "id", :absent) === id
    refute Map.has_key?(body, "result")
    error
  end

  defp assert_missing_tasks(conn) do
    assert %{"data" => %{"requiredCapabilities" => @extensions}} =
             assert_error(conn, 400, -32021, 1)
  end

  defp refute_unknown_task(error) do
    refute error["message"] =~ "Unknown task"
  end

  # Core 2026-07-28 CallToolResult, including the nested original result in GetTaskResult.
  defp payload(result) do
    assert %{
             "resultType" => "complete",
             "structuredContent" => %{} = payload,
             "content" => [%{"type" => "text", "text" => text}]
           } = result

    refute result["isError"]
    refute Map.has_key?(result, "taskId")
    assert JSON.decode!(text) == payload
    payload
  end

  defp assert_tool_error(result, field) do
    assert %{
             "resultType" => "complete",
             "isError" => true,
             "content" => [%{"type" => "text", "text" => message} | _]
           } = result

    assert is_binary(message) and message != ""
    if field, do: assert(message =~ field)
    refute Map.has_key?(result, "taskId")
  end

  # ext-tasks v0.2.3 schema/v2: CreateTaskResult and GetTaskResult.
  defp assert_task(result, type, status) do
    assert %{
             "resultType" => ^type,
             "status" => ^status,
             "taskId" => id,
             "createdAt" => created_at,
             "lastUpdatedAt" => updated_at,
             "ttlMs" => 86_700_000
           } = result

    assert id =~ ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}\z/i
    assert DateTime.compare(utc!(updated_at), utc!(created_at)) in [:eq, :gt]
    assert Map.has_key?(result, "result") == (type == "complete" and status == "completed")

    assert Map.has_key?(result, "error") == (type == "complete" and status == "failed")

    for key <- ~w(task inputRequests ttl pollInterval) do
      refute Map.has_key?(result, key)
    end

    id
  end

  defp utc!(timestamp) do
    assert {:ok, datetime, 0} = DateTime.from_iso8601(timestamp)
    datetime
  end

  # ext-tasks v0.2.3 schema/v2: CancelTaskResult and UpdateTaskResult.
  defp assert_ack(ack) do
    assert Map.delete(ack, "_meta") == %{"resultType" => "complete"}
  end

  defp order_fixture(owner, submitter \\ nil) do
    %{"id" => floor} = resource(owner, :post, "/floors", %{"name" => "Wire floor"})
    [%{"id" => revision}] = resource(owner, :get, "/floors/#{floor}/revisions")
    [%{"id" => group}] = resource(owner, :get, "/revisions/#{revision}/groups")

    %{"id" => lead} =
      resource(owner, :post, "/revisions/#{revision}/stations", %{
        "group_id" => group,
        "name" => "lead",
        "prompt" => "Do the work."
      })

    resource(owner, :patch, "/groups/#{group}", %{"root_station_id" => lead})

    resource(submitter || owner, :post, "/orders", %{
      "floor_id" => floor,
      "title" => "Customer transport",
      "request" => "Do the work.",
      "budget_nano" => 10_000_000_000
    })
  end
end
