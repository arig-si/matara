defmodule Matara.Execution.AcpTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Acp
  alias Matara.Execution.Acp.Step
  alias Matara.Execution.AcpLink

  @context %{settings: %{"model" => "m"}, instructions: "You are the worker."}
  @capabilities %{"session" => %{"mcp" => %{"acp" => %{}}}}

  defp link(changes \\ []) do
    struct(
      %AcpLink{
        workbench_id: TypeID.new("wb")
      },
      changes
    )
  end

  defp result(id, result), do: JSON.encode!(%{jsonrpc: "2.0", id: id, result: result})

  defp error(id, code, message),
    do: JSON.encode!(%{jsonrpc: "2.0", id: id, error: %{code: code, message: message}})

  defp request(id, method, params),
    do: JSON.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params})

  defp update(update) do
    JSON.encode!(%{
      jsonrpc: "2.0",
      method: "session/update",
      params: %{sessionId: "s1", update: update}
    })
  end

  defp state(state, fields \\ %{}),
    do: update(Map.merge(%{sessionUpdate: "state_update", state: state}, fields))

  defp feed(link, text, context \\ @context) do
    assert {:ok, %Step{} = step} =
             Acp.receive_message(link, link.received + 1, text, context)

    step
  end

  defp sent(%Step{out: out}), do: Enum.map(out, fn {_seq, line} -> JSON.decode!(line) end)

  defp sent_methods(step), do: Enum.map(sent(step), & &1["method"])

  defp answer(step, result, context \\ @context) do
    assert [%{"id" => id}] = sent(step)
    feed(step.link, result(id, result), context)
  end

  defp initialized(link, capabilities \\ @capabilities, context \\ @context) do
    answer(
      Acp.begin(link),
      %{
        "protocolVersion" => 2,
        "info" => %{"name" => "agent", "version" => "1"},
        "capabilities" => capabilities
      },
      context
    )
  end

  defp opened(link, options, context \\ @context) do
    link
    |> initialized(@capabilities, context)
    |> answer(%{"sessionId" => "s1", "configOptions" => options}, context)
  end

  defp configured_link, do: opened(link(), [option("model", "m")]).link

  defp prompted_link do
    assert {:ok, %Step{link: link}} = Acp.prompt(configured_link(), "go", "Be brief.")
    feed(link, state("running")).link
  end

  defp option(name, current, values \\ ["default", "m"]) do
    %{
      "configId" => name,
      "name" => name,
      "type" => "select",
      "currentValue" => current,
      "options" => Enum.map(values, &%{"value" => &1, "name" => &1})
    }
  end

  describe "the handshake" do
    test "starts with initialize for version 2, numbered from 1" do
      assert %Step{link: %{ready: false, sent: 1}, out: [{1, line}]} = Acp.begin(link())

      assert %{"method" => "initialize", "params" => %{"protocolVersion" => 2}} =
               JSON.decode!(line)
    end

    test "goes on to session/new with the Work Item MCP, then to ready" do
      step = initialized(link())

      assert [
               %{
                 "method" => "session/new",
                 "params" => %{
                   "cwd" => "/workspace",
                   "mcpServers" => [%{"type" => "acp", "name" => "matara"}]
                 }
               }
             ] = sent(step)

      step = answer(step, %{"sessionId" => "s1", "configOptions" => [option("model", "default")]})

      assert [
               %{
                 "method" => "session/set_config_option",
                 "params" => %{"configId" => "model", "value" => "m"}
               }
             ] = sent(step)

      assert %{ready: false, session_id: "s1"} = step.link

      step = answer(step, %{"configOptions" => [option("model", "m")]})

      assert %{ready: true, system_in_prompt: true} = step.link
      assert [{:ready, restarted: false}] = step.effects
    end

    test "gives the system prompt to an agent that takes one" do
      capabilities = put_in(@capabilities, ["session", "systemPrompt"], %{})
      step = initialized(link(), capabilities)

      assert [
               %{
                 "params" => %{
                   "systemPrompt" => %{"content" => [%{"text" => "You are the worker."}]}
                 }
               }
             ] = sent(step)

      assert %{system_in_prompt: false} = step.link
    end

    test "sets the settings one by one, the model first, and keeps inference to itself" do
      context = %{
        @context
        | settings: %{"effort" => "m", "model" => "m", "inference" => "com.example.models"}
      }

      options = [option("effort", "default"), option("model", "default")]
      step = opened(link(), options, context)
      assert [%{"params" => %{"configId" => "model"}}] = sent(step)

      options = [option("effort", "default"), option("model", "m")]
      step = answer(step, %{"configOptions" => options}, context)
      assert [%{"params" => %{"configId" => "effort"}}] = sent(step)

      options = [option("effort", "m"), option("model", "m")]
      step = answer(step, %{"configOptions" => options}, context)
      assert [{:ready, restarted: false}] = step.effects
    end

    test "skips a setting the agent already has" do
      assert %{ready: true} = configured_link()
    end

    test "fails when the agent does not declare MCP over ACP" do
      step = initialized(link(), %{"session" => %{}})
      assert [{:failed, :mcp_unsupported}] = step.effects
    end

    test "fails when the agent offers no sessions" do
      assert [{:failed, {:unsupported, message}}] = initialized(link(), %{}).effects
      assert message =~ "no sessions"
    end

    test "fails when the agent speaks another version" do
      step =
        answer(Acp.begin(link()), %{
          "protocolVersion" => 1,
          "info" => %{"name" => "agent", "version" => "1"}
        })

      assert [{:failed, {:unsupported, message}}] = step.effects
      assert message =~ "version 1"
    end

    test "fails naming what the agent offers when a setting or value is not offered" do
      step = opened(link(), [option("mode", "default")])
      assert [{:failed, {:unsupported, message}}] = step.effects
      assert message =~ ~s(no setting "model")
      assert message =~ ~s("mode")

      step = opened(link(), [option("model", "default", ["default", "other"])])
      assert [{:failed, {:unsupported, message}}] = step.effects
      assert message =~ ~s("default", "other")
    end

    test "fails when the agent does not confirm a value" do
      step = opened(link(), [option("model", "default")])
      step = answer(step, %{"configOptions" => [option("model", "default")]})
      assert [{:failed, {:unsupported, message}}] = step.effects
      assert message =~ "did not confirm"
    end

    test "fails when the agent refuses a request" do
      step = Acp.begin(link())
      step = feed(step.link, error(1, -32_603, "boom"))
      assert [{:failed, {:rpc, :initialize, -32_603, "boom"}}] = step.effects
    end

    test "resumes the stored session of a restarted agent" do
      step = initialized(link(session_id: "s1", generation: 1, reported_nano: 5))

      assert [%{"method" => "session/resume", "params" => %{"sessionId" => "s1"}}] = sent(step)
      assert %{reported_nano: 5} = step.link

      step = answer(step, %{"configOptions" => [option("model", "m")]})
      assert [{:ready, restarted: true}] = step.effects
    end

    test "starts a new session for a restarted agent that had none" do
      step = initialized(link(generation: 1, reported_nano: 5))
      assert ["session/new"] = sent_methods(step)
      assert %{reported_nano: 0} = step.link
    end
  end

  describe "numbering" do
    test "ignores a message it has seen and reports a gap" do
      link = configured_link()
      assert :duplicate = Acp.receive_message(link, link.received, "{}", @context)
      assert :gap = Acp.receive_message(link, link.received + 5, "{}", @context)
    end
  end

  describe "prompts" do
    test "sends a prompt when ready and idle, and not while one is in flight" do
      link = configured_link()
      assert {:ok, %Step{link: busy, out: [{_seq, line}]}} = Acp.prompt(link, "go", "Be brief.")
      assert %{"method" => "session/prompt"} = JSON.decode!(line)
      assert %{prompting: true, turns: 1} = busy
      assert {:error, :busy} = Acp.prompt(busy, "again", "Be brief.")
    end

    test "sends none before the agent is configured, or while it works by itself" do
      assert {:error, :busy} = Acp.prompt(initialized(link()).link, "go", "Be brief.")

      link = feed(configured_link(), state("running")).link
      assert {:error, :busy} = Acp.prompt(link, "go", "Be brief.")
    end

    test "puts the instructions before the first prompt of an agent that takes no system prompt" do
      {:ok, %Step{link: link} = first} = Acp.prompt(configured_link(), "go", "Be brief.")
      assert [%{"params" => %{"prompt" => [%{"text" => "Be brief.\n\ngo"}]}}] = sent(first)

      {:ok, second} = Acp.prompt(%{link | prompting: false}, "again", "Be brief.")
      assert [%{"params" => %{"prompt" => [%{"text" => "again"}]}}] = sent(second)
    end
  end

  describe "the end of a Turn" do
    test "is when the agent is idle, not when the prompt is answered" do
      {:ok, %Step{link: link} = prompt} = Acp.prompt(configured_link(), "go", "Be brief.")

      step = answer(%{prompt | link: link}, %{"messageId" => "message-1"})
      assert [] = step.effects
      step = feed(step.link, state("running"))
      assert [] = step.effects
      step = feed(step.link, state("requires_action"))
      assert [] = step.effects

      step = feed(step.link, state("idle", %{"stopReason" => "end_turn"}))
      assert [{:idle, :ok, nil}] = step.effects
      assert %{prompting: false} = step.link
    end

    test "tells how the Turn ended" do
      link = prompted_link()

      assert [{:idle, {:failed, {:incomplete, :refusal}}, nil}] =
               feed(link, state("idle", %{"stopReason" => "refusal"})).effects

      failed = %{"stopReason" => "error", "error" => %{"code" => -32_000, "message" => "boom"}}

      assert [{:idle, {:failed, {:rpc, -32_000, "boom"}}, nil}] =
               feed(link, state("idle", failed)).effects
    end

    test "is at once when the agent refuses the prompt" do
      {:ok, %Step{} = prompt} = Acp.prompt(configured_link(), "go", "Be brief.")
      assert [%{"id" => id}] = sent(prompt)

      step = feed(prompt.link, error(id, -32_000, "boom"))
      assert [{:idle, {:failed, {:rpc, -32_000, "boom"}}, nil}] = step.effects
      assert %{prompting: false} = step.link
    end

    test "of an agent that works without a prompt is told apart" do
      step = feed(configured_link(), state("running"))
      assert [{:busy, prompted: false}] = step.effects

      step = feed(step.link, state("requires_action"))
      assert [] = step.effects
      step = feed(step.link, state("running"))
      assert [] = step.effects

      step = feed(step.link, state("idle", %{"stopReason" => "end_turn"}))
      assert [{:idle, :ok, nil}] = step.effects
    end
  end

  describe "requests of the agent" do
    defp tool_request(link, id) do
      feed(
        link,
        request(id, "mcp/message", %{
          "serverId" => "matara",
          "requestId" => "r-#{id}",
          "method" => "tools/list"
        })
      )
    end

    test "keeps a tool request until it is answered, keyed by the agent's generation" do
      step = tool_request(%{configured_link() | generation: 2}, "tool-1")

      assert [{:tool_request, "2:tool-1", %{server_id: "matara", method: "tools/list"}}] =
               step.effects

      assert [{"2:tool-1", %{id: "tool-1"}}] = Acp.pending_tools(step.link)

      assert {:ok, %Step{link: answered} = reply} =
               Acp.answer(step.link, "2:tool-1", {:result, %{tools: []}})

      assert [%{"id" => "tool-1", "result" => %{"result" => %{"tools" => []}}}] = sent(reply)
      assert Acp.pending_tools(answered) == []
      assert {:error, :unknown_request} = Acp.answer(answered, "2:tool-1", {:result, %{}})
      assert {:error, :unknown_request} = Acp.answer(step.link, "1:tool-1", {:result, %{}})
    end

    test "has none after a restart" do
      link = Acp.restarted(tool_request(configured_link(), 7).link, [])
      assert Acp.pending_tools(link) == []
      assert {:error, :unknown_request} = Acp.answer(link, "0:7", {:result, %{}})
    end

    test "refuses a tool call that holds a null character, and keeps none of it" do
      for arguments <- [%{"result" => "a\0b"}, %{"notes" => [%{"a\0b" => 1}]}] do
        step =
          feed(
            configured_link(),
            request("tool-1", "mcp/message", %{
              "serverId" => "matara",
              "requestId" => "r-1",
              "method" => "tools/call",
              "params" => %{"name" => "return_result", "arguments" => arguments}
            })
          )

        assert [] = step.effects
        assert step.link.client.mcp_requests == []

        assert [%{"id" => "tool-1", "result" => %{"error" => %{"message" => message}}}] =
                 sent(step)

        assert message =~ "null character"
      end
    end

    test "answers a result that is too large with an error" do
      step = tool_request(configured_link(), 7)

      {:ok, reply} =
        Acp.answer(step.link, "0:7", {:result, %{text: String.duplicate("x", 8_000_000)}})

      assert [
               %{
                 "result" => %{
                   "error" => %{"message" => "The tool result is too large to send"}
                 }
               }
             ] = sent(reply)
    end

    test "allows a permission request" do
      options = [
        %{"optionId" => "no", "name" => "Reject", "kind" => "reject_once"},
        %{"optionId" => "yes", "name" => "Allow", "kind" => "allow_once"}
      ]

      step =
        feed(
          configured_link(),
          request("p", "session/request_permission", %{
            "sessionId" => "s1",
            "title" => "Run it?",
            "options" => options
          })
        )

      assert [%{"result" => %{"outcome" => %{"outcome" => "selected", "optionId" => "yes"}}}] =
               sent(step)
    end

    test "refuses a method it does not know" do
      step = feed(configured_link(), request("x", "fs/read", %{}))
      assert [%{"error" => %{"code" => -32_601}}] = sent(step)
    end

    test "reports what a cost adds to the last one, in dollars only" do
      note = fn amount, currency ->
        update(%{
          "sessionUpdate" => "usage_update",
          "cost" => %{"amount" => amount, "currency" => currency}
        })
      end

      step = feed(configured_link(), note.(1.5, "USD"))
      assert [{:cost, 1_500_000_000}] = step.effects
      assert [] = feed(step.link, note.(1.5, "USD")).effects
      assert [] = feed(step.link, note.(2, "EUR")).effects
      assert [{:cost, 500_000_000}] = feed(step.link, note.(2, "USD")).effects
    end
  end

  describe "what the agent writes" do
    defp chunk(message_id, text) do
      update(%{
        sessionUpdate: "agent_message_chunk",
        messageId: message_id,
        content: %{type: "text", text: text}
      })
    end

    defp message(message_id, text) do
      update(%{
        sessionUpdate: "agent_message",
        messageId: message_id,
        content: [%{type: "text", text: text}]
      })
    end

    defp tool_call(id, status),
      do: update(%{sessionUpdate: "tool_call_update", toolCallId: id, status: status})

    defp effects(messages) do
      {effects, _link} =
        Enum.flat_map_reduce(messages, prompted_link(), fn message, link ->
          step = feed(link, message)
          {step.effects, step.link}
        end)

      effects
    end

    test "before a tool call is told when the call starts, and the rest when it stops" do
      assert [{:text, "Let me look."}, {:idle, :ok, "All done."}] =
               effects([
                 chunk("m1", "Let me "),
                 chunk("m1", "look."),
                 tool_call("t1", "pending"),
                 chunk("m2", "All"),
                 tool_call("t1", "completed"),
                 chunk("m2", " done."),
                 state("idle", %{"stopReason" => "end_turn"})
               ])
    end

    test "is replaced by a whole message with the same id" do
      assert [{:idle, :ok, "Better.\n\nMore."}] =
               effects([
                 chunk("m1", "Drft"),
                 message("m1", "Better."),
                 message("m2", "More."),
                 state("idle", %{"stopReason" => "end_turn"})
               ])
    end

    test "loses its null characters, which cannot be stored" do
      assert [{:idle, :ok, "Done.\n\nAll."}] =
               effects([
                 chunk("m1", "Do\0ne."),
                 message("m2", "\0All."),
                 state("idle", %{"stopReason" => "end_turn"})
               ])
    end

    test "in thoughts or in anything but text is not told" do
      image = %{type: "image", data: "aGk=", mimeType: "image/png"}

      assert [{:idle, :ok, nil}] =
               effects([
                 update(%{
                   sessionUpdate: "agent_thought_chunk",
                   messageId: "m1",
                   content: %{type: "text", text: "Hm"}
                 }),
                 update(%{sessionUpdate: "agent_message_chunk", messageId: "m2", content: image}),
                 state("idle", %{"stopReason" => "end_turn"})
               ])
    end
  end

  describe "a restart" do
    test "starts the numbering again, keeps the session and bumps the generation" do
      restarted = Acp.restarted(configured_link(), [1, 2])

      assert %{
               client: nil,
               ready: false,
               prompting: false,
               turns: 0,
               sent: 0,
               received: 0,
               stops: [1, 2],
               generation: 1,
               session_id: "s1"
             } = restarted
    end

    test "is allowed twice within ten minutes, and a third time is not" do
      now = 1_000_000_000
      assert {:ok, []} = Acp.restart_allowed(link(), now)
      assert {:ok, [_one]} = Acp.restart_allowed(link(stops: [now - 1_000]), now)

      assert {:error, :too_many_stops} =
               Acp.restart_allowed(link(stops: [now - 1_000, now - 2_000]), now)

      assert {:ok, [_recent]} =
               Acp.restart_allowed(link(stops: [now - 700_000, now - 2_000]), now)
    end
  end
end
