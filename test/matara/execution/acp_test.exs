defmodule Matara.Execution.AcpTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Acp
  alias Matara.Execution.Acp.Step
  alias Matara.Execution.AcpLink

  @context %{settings: %{"model" => "m"}, system: "You are the worker."}
  @capabilities %{"session" => %{"mcp" => %{"acp" => %{}}}}

  defp link(changes \\ []) do
    struct(
      %AcpLink{
        workbench_id: TypeID.new("wb"),
        work_item_id: TypeID.new("wi")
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
    assert {:ok, %Step{link: link}} = Acp.prompt(configured_link(), "go")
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
      assert [:ready] = step.effects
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

    test "sets the settings one by one, the model first" do
      context = %{@context | settings: %{"effort" => "m", "model" => "m"}}

      options = [option("effort", "default"), option("model", "default")]
      step = opened(link(), options, context)
      assert [%{"params" => %{"configId" => "model"}}] = sent(step)

      options = [option("effort", "default"), option("model", "m")]
      step = answer(step, %{"configOptions" => options}, context)
      assert [%{"params" => %{"configId" => "effort"}}] = sent(step)

      options = [option("effort", "m"), option("model", "m")]
      step = answer(step, %{"configOptions" => options}, context)
      assert [:ready] = step.effects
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
      assert [:ready] = step.effects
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
      assert {:ok, %Step{link: busy, out: [{_seq, line}]}} = Acp.prompt(link, "go")
      assert %{"method" => "session/prompt"} = JSON.decode!(line)
      assert %{turn_state: :prompting, turns: 1} = busy
      assert {:error, :busy} = Acp.prompt(busy, "again")
    end

    test "sends none before the agent is configured, or while it works by itself" do
      assert {:error, :busy} = Acp.prompt(initialized(link()).link, "go")

      link = feed(configured_link(), state("running")).link
      assert {:error, :busy} = Acp.prompt(link, "go")
    end

    test "refuses a prompt that does not fit on the wire and numbers nothing" do
      link = configured_link()
      assert {:error, :too_large} = Acp.prompt(link, String.duplicate("x", 8_000_000))
    end
  end

  describe "the end of a Turn" do
    test "is when the agent is idle, not when the prompt is answered" do
      {:ok, %Step{link: link} = prompt} = Acp.prompt(configured_link(), "go")

      step = answer(%{prompt | link: link}, %{"messageId" => "message-1"})
      assert [] = step.effects
      step = feed(step.link, state("running"))
      assert [] = step.effects
      step = feed(step.link, state("requires_action"))
      assert [] = step.effects

      step = feed(step.link, state("idle", %{"stopReason" => "end_turn"}))
      assert [{:turn_ended, :ok}] = step.effects
      assert %{turn_state: :idle} = step.link
    end

    test "tells how the Turn ended" do
      link = prompted_link()

      assert [{:turn_ended, {:failed, {:incomplete, :refusal}}}] =
               feed(link, state("idle", %{"stopReason" => "refusal"})).effects

      failed = %{"stopReason" => "error", "error" => %{"code" => -32_000, "message" => "boom"}}

      assert [{:turn_ended, {:failed, {:rpc, -32_000, "boom"}}}] =
               feed(link, state("idle", failed)).effects
    end

    test "counts the Turns that failed in a row, and keeps the last failure" do
      failed = state("idle", %{"stopReason" => "refusal"})

      assert %{turn_state: :failed, failed_turns: 1, turn_failure: failure} =
               link = feed(prompted_link(), failed).link

      assert failure == "{:incomplete, :refusal}"

      {:ok, %Step{link: link}} = Acp.prompt(link, "again")
      link = feed(link, state("running")).link

      assert %{turn_state: :failed, failed_turns: 2} = feed(link, failed).link

      assert %{turn_state: :idle, failed_turns: 0, turn_failure: nil} =
               feed(link, state("idle", %{"stopReason" => "end_turn"})).link
    end

    test "is at once when the agent refuses the prompt" do
      {:ok, %Step{} = prompt} = Acp.prompt(configured_link(), "go")
      assert [%{"id" => id}] = sent(prompt)

      step = feed(prompt.link, error(id, -32_000, "boom"))
      assert [{:turn_ended, {:failed, {:rpc, -32_000, "boom"}}}] = step.effects
      assert %{turn_state: :failed, failed_turns: 1} = step.link
    end

    test "of an agent that works without a prompt is told apart" do
      step = feed(configured_link(), state("running"))
      assert [:unprompted_started] = step.effects

      step = feed(step.link, state("requires_action"))
      assert [] = step.effects
      step = feed(step.link, state("running"))
      assert [] = step.effects

      step = feed(step.link, state("idle", %{"stopReason" => "end_turn"}))
      assert [:unprompted_ended] = step.effects
    end

    test "of an agent that works without a prompt takes the place of continue, not of a retry" do
      for {before, during} <- [interrupted: :idle, failed: :failed] do
        link = %{configured_link() | turn_state: before}
        assert %{turn_state: ^during} = feed(link, state("running")).link
      end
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
      link = Acp.restarted(tool_request(configured_link(), 7).link, 1_000)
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

    test "reports a cost" do
      note =
        update(%{
          "sessionUpdate" => "usage_update",
          "cost" => %{"amount" => 1.5, "currency" => "USD"}
        })

      assert [{:cost, %{amount: 1.5, currency: "USD"}}] = feed(configured_link(), note).effects
    end
  end

  describe "a restart" do
    test "starts the numbering again, keeps what belongs to the session and bumps the generation" do
      now = 1_000_000_000
      recent = now - 1_000

      link = %{
        configured_link()
        | turns: 2,
          system_in_prompt: true,
          stops: [now - 700_000, recent]
      }

      restarted = Acp.restarted(link, now)

      assert %{
               client: nil,
               ready: false,
               turn_state: :idle,
               turns: 2,
               system_in_prompt: true,
               sent: 0,
               received: 0,
               stops: [^recent, ^now],
               generation: 1,
               session_id: "s1"
             } = restarted
    end

    test "interrupts a Turn that is open, has failed or was interrupted before" do
      link = %{configured_link() | failed_turns: 2, turn_failure: ":boom"}

      for turn_state <- [:prompting, :failed, :interrupted] do
        assert %{turn_state: :interrupted, failed_turns: 0, turn_failure: nil} =
                 Acp.restarted(%{link | turn_state: turn_state}, 1_000)
      end
    end

    test "is allowed twice within ten minutes, and a third time is not" do
      now = 1_000_000_000
      assert Acp.restart_allowed?(link(), now)
      assert Acp.restart_allowed?(link(stops: [now - 1_000]), now)
      refute Acp.restart_allowed?(link(stops: [now - 1_000, now - 2_000]), now)
      assert Acp.restart_allowed?(link(stops: [now - 700_000, now - 2_000]), now)
    end
  end
end
