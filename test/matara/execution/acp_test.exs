defmodule Matara.Execution.AcpTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Acp
  alias Matara.Execution.Acp.Step
  alias Matara.Execution.AcpLink

  @context %{settings: %{"model" => "m"}, system: "You are the worker."}
  @acp %{"mcpCapabilities" => %{"acp" => true}}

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

  defp request(id, method, params),
    do: JSON.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params})

  defp feed(link, seq, text, context \\ @context) do
    assert {:ok, %Step{} = step} = Acp.receive_message(link, seq, text, context)
    step
  end

  defp sent_methods(%Step{out: out}),
    do: for({_seq, line} <- out, do: JSON.decode!(line)["method"])

  defp configured_link do
    link = link()
    %Step{link: link} = Acp.begin(link)

    %Step{link: link} =
      feed(link, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))

    %Step{link: link} =
      feed(link, 2, result(2, %{"sessionId" => "s1", "configOptions" => [model_option("m")]}))

    link
  end

  defp model_option(current) do
    %{
      "id" => "model",
      "category" => "model",
      "type" => "select",
      "currentValue" => current,
      "options" => [%{"value" => "default"}, %{"value" => "m"}]
    }
  end

  describe "the handshake" do
    test "starts with initialize, numbered from 1" do
      assert %Step{
               link: %{handshake_state: :initializing, request_kind: :initialize, sent: 1},
               out: [{1, line}]
             } = Acp.begin(link())

      assert %{"method" => "initialize", "id" => 1} = JSON.decode!(line)
    end

    test "goes on to session/new with the Work Item MCP, then to ready" do
      %Step{link: link} = Acp.begin(link())

      step = feed(link, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))
      assert ["session/new"] = sent_methods(step)

      assert %{"params" => %{"mcpServers" => [%{"type" => "acp", "name" => "matara"}]}} =
               step.out |> hd() |> elem(1) |> JSON.decode!()

      step =
        feed(
          step.link,
          2,
          result(2, %{"sessionId" => "s1", "configOptions" => [model_option("default")]})
        )

      assert ["session/set_config_option"] = sent_methods(step)

      assert %{handshake_state: :configuring, session_id: "s1", request_kind: :configure} =
               step.link

      step = feed(step.link, 3, result(3, %{"configOptions" => [model_option("m")]}))

      assert %{handshake_state: :done, request_id: nil} = step.link
      assert [{:ready, %{prepend_system?: true, reported: 0}}] = step.effects
    end

    test "skips the model when the agent already has it" do
      link = configured_link()
      assert %{handshake_state: :done} = link
    end

    test "fails when the agent does not declare MCP over ACP" do
      %Step{link: link} = Acp.begin(link())
      step = feed(link, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => %{}}))
      assert [{:failed, :mcp_unsupported}] = step.effects
    end

    test "fails when the model is not offered" do
      %Step{link: link} = Acp.begin(link())
      step = feed(link, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))
      other = %{model_option("default") | "options" => [%{"value" => "default"}]}
      step = feed(step.link, 2, result(2, %{"sessionId" => "s1", "configOptions" => [other]}))
      assert [{:failed, {:unsupported, _message}}] = step.effects
    end

    test "resumes the stored session of a restarted agent that can resume" do
      link = link(session_id: "s1", generation: 1, resumable: true)
      %Step{link: link} = Acp.begin(link)

      capabilities = %{
        "mcpCapabilities" => %{"acp" => true},
        "sessionCapabilities" => %{"resume" => %{}}
      }

      step =
        feed(link, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => capabilities}))

      assert ["session/resume"] = sent_methods(step)
      assert %{"params" => %{"sessionId" => "s1"}} = step.out |> hd() |> elem(1) |> JSON.decode!()
    end

    test "starts a new session for a restarted agent that cannot resume" do
      %Step{link: link} = Acp.begin(link(session_id: "s1", generation: 1))
      step = feed(link, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))
      assert ["session/new"] = sent_methods(step)
      assert %{reported_nano: 0} = step.link
    end
  end

  describe "numbering" do
    test "ignores a message it has seen and reports a gap" do
      link = configured_link()
      assert :duplicate = Acp.receive_message(link, 2, "{}", @context)
      assert :gap = Acp.receive_message(link, 9, "{}", @context)
    end
  end

  describe "prompts" do
    test "sends a prompt when ready and idle, and not while one is in flight" do
      link = configured_link()
      assert {:ok, %Step{link: busy, out: [{_seq, line}]}} = Acp.prompt(link, "go", false)
      assert %{"method" => "session/prompt"} = JSON.decode!(line)
      assert %{request_kind: :prompt, turns: 1} = busy
      assert {:error, :busy} = Acp.prompt(busy, "again", false)
    end

    test "accepts the opening prompt once" do
      link = configured_link()
      assert %{turns: 0} = link
      assert {:ok, %Step{link: introduced}} = Acp.prompt(link, "hello", true)
      assert %{turns: 1} = introduced

      assert {:error, :opening_sent} =
               Acp.prompt(%{introduced | request_kind: nil, request_id: nil}, "hello", true)
    end

    test "refuses a prompt that does not fit on the wire and numbers nothing" do
      link = configured_link()
      assert {:error, :too_large} = Acp.prompt(link, String.duplicate("x", 8_000_000), false)
    end

    test "tells how a Turn ended" do
      {:ok, %Step{link: link}} = Acp.prompt(configured_link(), "go", false)
      id = link.request_id

      assert [{:turn_ended, :ok}] =
               feed(link, 3, result(id, %{"stopReason" => "end_turn"})).effects

      assert [{:turn_ended, {:failed, {:incomplete, "refusal"}}}] =
               feed(link, 3, result(id, %{"stopReason" => "refusal"})).effects

      error = JSON.encode!(%{jsonrpc: "2.0", id: id, error: %{code: -32_000, message: "boom"}})
      assert [{:turn_ended, {:failed, {:rpc, -32_000, "boom"}}}] = feed(link, 3, error).effects
    end
  end

  describe "requests of the agent" do
    test "keeps a tool request until it is answered, keyed by the agent's generation" do
      link = %{configured_link() | generation: 2}

      step =
        feed(
          link,
          3,
          request("tool-1", "mcp/message", %{"serverId" => "matara", "method" => "tools/list"})
        )

      assert [{:tool_request, "2:tool-1", %{"method" => "tools/list"}}] = step.effects
      assert %{"2:tool-1" => %{"id" => "tool-1"}} = step.link.pending_tools

      assert {:ok, %Step{link: answered, out: [{_seq, line}]}} =
               Acp.answer(step.link, "2:tool-1", {:mcp, %{tools: []}})

      assert %{"id" => "tool-1", "result" => %{"result" => %{"tools" => []}}} = JSON.decode!(line)
      assert answered.pending_tools == %{}
      assert {:error, :unknown_request} = Acp.answer(answered, "2:tool-1", {:mcp, %{}})
      assert {:error, :unknown_request} = Acp.answer(step.link, "1:tool-1", {:mcp, %{}})
    end

    test "answers a result that is too large with an error" do
      link = configured_link()
      step = feed(link, 3, request(7, "mcp/message", %{}))

      {:ok, %Step{out: [{_seq, line}]}} =
        Acp.answer(step.link, "0:7", {:mcp, %{text: String.duplicate("x", 8_000_000)}})

      assert %{"error" => %{"message" => "The tool result is too large to send"}} =
               JSON.decode!(line)
    end

    test "allows a permission request" do
      options = [
        %{"optionId" => "no", "kind" => "reject_once"},
        %{"optionId" => "yes", "kind" => "allow_once"}
      ]

      step =
        feed(
          configured_link(),
          3,
          request("p", "session/request_permission", %{"options" => options})
        )

      assert [{_seq, line}] = step.out

      assert %{"result" => %{"outcome" => %{"outcome" => "selected", "optionId" => "yes"}}} =
               JSON.decode!(line)
    end

    test "refuses a method it does not know" do
      step = feed(configured_link(), 3, request("x", "fs/read", %{}))
      assert [{_seq, line}] = step.out
      assert %{"error" => %{"code" => -32_601}} = JSON.decode!(line)
    end

    test "reports a cost" do
      note =
        JSON.encode!(%{
          jsonrpc: "2.0",
          method: "session/update",
          params: %{
            "update" => %{
              "sessionUpdate" => "usage_update",
              "cost" => %{"amount" => 1.5, "currency" => "USD"}
            }
          }
        })

      assert [{:cost, %{"amount" => 1.5}}] = feed(configured_link(), 3, note).effects
    end
  end

  describe "a restart" do
    test "starts the numbering again and bumps the generation" do
      link = %{configured_link() | pending_tools: %{"0:a" => %{}}}
      restarted = Acp.restarted(link, [1, 2])

      assert %{
               handshake_state: :not_started,
               turns: 0,
               sent: 0,
               received: 0,
               next_request: 1,
               request_id: nil,
               pending_tools: pending,
               stops: [1, 2],
               generation: 1,
               session_id: "s1"
             } = restarted

      assert pending == %{}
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
