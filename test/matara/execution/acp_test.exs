defmodule Matara.Execution.AcpTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Acp
  alias Matara.Execution.Acp.Step
  alias Matara.Execution.ConversationRecord

  @context %{settings: %{"model" => "m"}, system: "You are the worker."}
  @acp %{"mcpCapabilities" => %{"acp" => true}}

  defp record(changes \\ []) do
    struct(
      %ConversationRecord{
        workbench_id: TypeID.new("wb"),
        work_item_id: TypeID.new("wi")
      },
      changes
    )
  end

  defp result(id, result), do: JSON.encode!(%{jsonrpc: "2.0", id: id, result: result})

  defp request(id, method, params),
    do: JSON.encode!(%{jsonrpc: "2.0", id: id, method: method, params: params})

  defp feed(record, seq, text, context \\ @context) do
    assert {:ok, %Step{} = step} = Acp.receive_message(record, seq, text, context)
    step
  end

  defp sent_methods(%Step{out: out}),
    do: for({_seq, line} <- out, do: JSON.decode!(line)["method"])

  defp configured_record do
    record = record()
    %Step{record: record} = Acp.begin(record)

    %Step{record: record} =
      feed(record, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))

    %Step{record: record} =
      feed(record, 2, result(2, %{"sessionId" => "s1", "configOptions" => [model_option("m")]}))

    record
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
               record: %{phase: :initializing, intro: :first, request_kind: :initialize, sent: 1},
               out: [{1, line}]
             } = Acp.begin(record())

      assert %{"method" => "initialize", "id" => 1} = JSON.decode!(line)
    end

    test "goes on to session/new with the Work Item MCP, then to ready" do
      %Step{record: record} = Acp.begin(record())

      step = feed(record, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))
      assert ["session/new"] = sent_methods(step)

      assert %{"params" => %{"mcpServers" => [%{"type" => "acp", "name" => "matara"}]}} =
               step.out |> hd() |> elem(1) |> JSON.decode!()

      step =
        feed(
          step.record,
          2,
          result(2, %{"sessionId" => "s1", "configOptions" => [model_option("default")]})
        )

      assert ["session/set_config_option"] = sent_methods(step)
      assert %{phase: :configuring, session_id: "s1", request_kind: :configure} = step.record

      step = feed(step.record, 3, result(3, %{"configOptions" => [model_option("m")]}))

      assert %{phase: :ready, request_id: nil} = step.record
      assert [{:ready, %{intro: :first, prepend_system?: true, reported: 0}}] = step.effects
    end

    test "skips the model when the agent already has it" do
      record = configured_record()
      assert %{phase: :ready} = record
    end

    test "fails when the agent does not declare MCP over ACP" do
      %Step{record: record} = Acp.begin(record())
      step = feed(record, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => %{}}))
      assert [{:failed, :mcp_unsupported}] = step.effects
    end

    test "fails when the model is not offered" do
      %Step{record: record} = Acp.begin(record())
      step = feed(record, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))
      other = %{model_option("default") | "options" => [%{"value" => "default"}]}
      step = feed(step.record, 2, result(2, %{"sessionId" => "s1", "configOptions" => [other]}))
      assert [{:failed, {:unsupported, _message}}] = step.effects
    end

    test "resumes the stored session of a restarted agent that can resume" do
      record = record(session_id: "s1", intro: :restarted, resumable: true)
      %Step{record: record} = Acp.begin(record)

      capabilities = %{
        "mcpCapabilities" => %{"acp" => true},
        "sessionCapabilities" => %{"resume" => %{}}
      }

      step =
        feed(record, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => capabilities}))

      assert ["session/resume"] = sent_methods(step)
      assert %{"params" => %{"sessionId" => "s1"}} = step.out |> hd() |> elem(1) |> JSON.decode!()
    end

    test "starts a new session for a restarted agent that cannot resume" do
      %Step{record: record} = Acp.begin(record(session_id: "s1", intro: :restarted))
      step = feed(record, 1, result(1, %{"protocolVersion" => 1, "agentCapabilities" => @acp}))
      assert ["session/new"] = sent_methods(step)
      assert %{reported_nano: 0} = step.record
    end
  end

  describe "numbering" do
    test "ignores a message it has seen and reports a gap" do
      record = configured_record()
      assert :duplicate = Acp.receive_message(record, 2, "{}", @context)
      assert :gap = Acp.receive_message(record, 9, "{}", @context)
    end
  end

  describe "prompts" do
    test "sends a prompt when ready and idle, and not while one is in flight" do
      record = configured_record()
      assert {:ok, %Step{record: busy, out: [{_seq, line}]}} = Acp.prompt(record, "go", false)
      assert %{"method" => "session/prompt"} = JSON.decode!(line)
      assert %{request_kind: :prompt, turns: 1} = busy
      assert {:error, :busy} = Acp.prompt(busy, "again", false)
    end

    test "accepts an intro once" do
      record = configured_record()
      assert %{intro: :first} = record
      assert {:ok, %Step{record: introduced}} = Acp.prompt(record, "hello", true)
      assert %{intro: nil} = introduced

      assert {:error, :already_introduced} =
               Acp.prompt(%{introduced | request_kind: nil, request_id: nil}, "hello", true)
    end

    test "refuses a prompt that does not fit on the wire and numbers nothing" do
      record = configured_record()
      assert {:error, :too_large} = Acp.prompt(record, String.duplicate("x", 8_000_000), false)
    end

    test "tells how a Turn ended" do
      {:ok, %Step{record: record}} = Acp.prompt(configured_record(), "go", false)
      id = record.request_id

      assert [{:turn_ended, :ok}] =
               feed(record, 3, result(id, %{"stopReason" => "end_turn"})).effects

      assert [{:turn_ended, {:failed, {:incomplete, "refusal"}}}] =
               feed(record, 3, result(id, %{"stopReason" => "refusal"})).effects

      error = JSON.encode!(%{jsonrpc: "2.0", id: id, error: %{code: -32_000, message: "boom"}})
      assert [{:turn_ended, {:failed, {:rpc, -32_000, "boom"}}}] = feed(record, 3, error).effects
    end
  end

  describe "requests of the agent" do
    test "keeps a tool request until it is answered, keyed by the agent's generation" do
      record = %{configured_record() | generation: 2}

      step =
        feed(
          record,
          3,
          request("tool-1", "mcp/message", %{"serverId" => "matara", "method" => "tools/list"})
        )

      assert [{:tool_request, "2:tool-1", %{"method" => "tools/list"}}] = step.effects
      assert %{"2:tool-1" => %{"id" => "tool-1"}} = step.record.pending_tools

      assert {:ok, %Step{record: answered, out: [{_seq, line}]}} =
               Acp.answer(step.record, "2:tool-1", {:mcp, %{tools: []}})

      assert %{"id" => "tool-1", "result" => %{"result" => %{"tools" => []}}} = JSON.decode!(line)
      assert answered.pending_tools == %{}
      assert {:error, :unknown_request} = Acp.answer(answered, "2:tool-1", {:mcp, %{}})
      assert {:error, :unknown_request} = Acp.answer(step.record, "1:tool-1", {:mcp, %{}})
    end

    test "answers a result that is too large with an error" do
      record = configured_record()
      step = feed(record, 3, request(7, "mcp/message", %{}))

      {:ok, %Step{out: [{_seq, line}]}} =
        Acp.answer(step.record, "0:7", {:mcp, %{text: String.duplicate("x", 8_000_000)}})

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
          configured_record(),
          3,
          request("p", "session/request_permission", %{"options" => options})
        )

      assert [{_seq, line}] = step.out

      assert %{"result" => %{"outcome" => %{"outcome" => "selected", "optionId" => "yes"}}} =
               JSON.decode!(line)
    end

    test "refuses a method it does not know" do
      step = feed(configured_record(), 3, request("x", "fs/read", %{}))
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

      assert [{:cost, %{"amount" => 1.5}}] = feed(configured_record(), 3, note).effects
    end
  end

  describe "a restart" do
    test "starts the numbering again and bumps the generation" do
      record = %{configured_record() | pending_tools: %{"0:a" => %{}}}
      restarted = Acp.restarted(record, [1, 2])

      assert %{
               phase: :start,
               intro: :restarted,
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
      assert {:ok, []} = Acp.restart_allowed(record(), now)
      assert {:ok, [_one]} = Acp.restart_allowed(record(stops: [now - 1_000]), now)

      assert {:error, :too_many_stops} =
               Acp.restart_allowed(record(stops: [now - 1_000, now - 2_000]), now)

      assert {:ok, [_recent]} =
               Acp.restart_allowed(record(stops: [now - 700_000, now - 2_000]), now)
    end
  end
end
