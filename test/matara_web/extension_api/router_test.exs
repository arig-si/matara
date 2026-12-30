defmodule MataraWeb.ExtensionAPI.RouterTest do
  use Matara.DataCase, async: true

  import Matara.ExecutionFixtures

  alias Matara.Execution.Workbenches
  alias Matara.Ids
  alias MataraWeb.ExtensionAPI.Router
  alias MataraWeb.ScriptedWorkbenchProvider

  @unavailable {:error, -32_012, "Workbench unavailable"}
  @unknown {:error, -32_004, "Unknown Workbench"}

  setup do
    setup_execution(dispatcher?: false)
  end

  defp record(ctx, state \\ :ready) do
    wb = Ids.new_workbench_id()

    {:ok, _} =
      Workbenches.insert(
        id: wb,
        work_item_id: Ids.new_work_item_id(),
        provider_id: ctx.provider.id,
        offer: "general",
        state: state
      )

    to_string(wb)
  end

  defp ask(method, params) do
    handler = Map.fetch!(Router.handlers(), method)
    handler.handle_request("com.example.a", method, params)
  end

  defp exec(params), do: ask("workbench/exec", params)

  defp provider(ctx, reply) do
    {_agent, provider} = start_agent(ctx, [])
    ScriptedWorkbenchProvider.script(provider, "workbench/exec", reply)
  end

  test "runs the command through the Workbench's provider", ctx do
    provider(
      ctx,
      {:ok, %{"exitCode" => 2, "stdout" => "o", "stderr" => "e", "truncated" => false}}
    )

    wb = record(ctx)

    assert {:ok, %{exitCode: 2, stdout: "o", stderr: "e", truncated: false}} =
             exec(%{
               "workbenchId" => wb,
               "command" => ["sh", "-s"],
               "stdin" => "x",
               "env" => %{"A" => "b"},
               "timeoutMs" => 5_000
             })

    assert_receive {:from_matara, "workbench/exec", params}

    assert params == %{
             "workbenchId" => wb,
             "command" => ["sh", "-s"],
             "stdin" => "x",
             "env" => %{"A" => "b"},
             "timeoutMs" => 5_000
           }
  end

  test "keeps unknown provider errors out of the Extension protocol", ctx do
    provider(ctx, {:error, -32_013, "Provider-specific failure"})

    assert {:error, -32_603, "Internal error"} =
             exec(%{"workbenchId" => record(ctx), "command" => ["true"]})
  end

  test "passes a timed out command on", ctx do
    provider(ctx, {:error, -32_007, "Command timed out"})

    assert {:error, -32_007, "Command timed out"} =
             exec(%{"workbenchId" => record(ctx), "command" => ["true"]})
  end

  test "does not know a Workbench that was never recorded", _ctx do
    command = ["true"]

    assert exec(%{"workbenchId" => to_string(Ids.new_workbench_id()), "command" => command}) ==
             @unknown

    assert exec(%{"workbenchId" => "nonsense", "command" => command}) == @unknown
  end

  test "cannot use a Workbench that is not ready or whose provider is away", ctx do
    assert exec(%{"workbenchId" => record(ctx, :creating), "command" => ["true"]}) ==
             @unavailable

    assert exec(%{"workbenchId" => record(ctx, :failed), "command" => ["true"]}) ==
             @unavailable

    assert exec(%{"workbenchId" => record(ctx), "command" => ["true"]}) == @unavailable
  end

  test "refuses params that do not fit", _ctx do
    for params <- [
          %{},
          %{"workbenchId" => "wb_1", "command" => "true"},
          %{"workbenchId" => "wb_1", "command" => [1]},
          %{"workbenchId" => "wb_1", "command" => [], "env" => %{"A" => 1}},
          %{"workbenchId" => "wb_1", "command" => [], "stdin" => 1},
          %{"workbenchId" => "wb_1", "command" => [], "timeoutMs" => 0},
          %{"workbenchId" => "wb_1", "command" => [], "timeoutMs" => 3_600_001}
        ] do
      assert {:error, -32_602, "Invalid params"} = exec(params)
    end
  end

  describe "workItem/get" do
    defp get(work_item_id) do
      params = %{"workItemId" => work_item_id}
      ask("workItem/get", params)
    end

    test "says whether the Work Item has ended", ctx do
      id = work_item(ctx.provider, %{}, %{}, [])
      assert get(id) == {:ok, %{ended: false}}

      member = Matara.Accounts.scope_for_user(Matara.AcceptanceFixtures.user(:member))
      Matara.WorkFixtures.cancel_work_item(member, id, %{})
      Matara.WorkSubscribers.run(Matara.WorkSubscribers.all())
      assert get(id) == {:ok, %{ended: true}}
    end

    test "does not know a Work Item that does not exist" do
      unknown = {:error, -32_014, "Unknown Work Item"}
      assert get(to_string(Ids.new_work_item_id())) == unknown
      assert get("nonsense") == unknown
      assert get(nil) == {:error, -32_602, "Invalid params"}
    end
  end

  describe "file/write" do
    @from "https://files.example/cat.png?signature=abc"

    defp write(params), do: ask("file/write", params)

    test "asks the Workbench's provider to write the file", ctx do
      {_agent, provider} = start_agent(ctx, [])
      ScriptedWorkbenchProvider.script(provider, "file/write", {:ok, %{}})
      wb = record(ctx)

      assert {:ok, %{}} = write(%{"workbenchId" => wb, "path" => "cat.png", "from" => @from})

      assert_receive {:from_matara, "file/write", params}

      assert params == %{
               "workbenchId" => wb,
               "path" => "cat.png",
               "from" => @from,
               "timeoutMs" => 120_000
             }
    end

    test "passes on why a transfer failed", ctx do
      {_agent, provider} = start_agent(ctx, [])
      reason = "the address answered 403 Forbidden"

      ScriptedWorkbenchProvider.script(
        provider,
        "file/write",
        {:error, -32_008, "Transfer failed", reason}
      )

      assert {:error, -32_008, "Transfer failed", ^reason} =
               write(%{"workbenchId" => record(ctx), "path" => "cat.png", "from" => @from})
    end

    test "needs a ready Workbench", ctx do
      params = %{"path" => "cat.png", "from" => @from}

      assert write(Map.put(params, "workbenchId", record(ctx, :creating))) == @unavailable
      assert write(Map.put(params, "workbenchId", "nonsense")) == @unknown
    end

    test "refuses params that do not fit" do
      fit = %{"workbenchId" => "wb_1", "path" => "cat.png", "from" => @from}

      for {name, value} <- [
            {"path", ""},
            {"path", nil},
            {"from", "http://files.example/cat.png"},
            {"from", "ftp://files.example/cat.png"},
            {"from", "/files/7"},
            {"from", "https:///cat.png"},
            {"from", nil},
            {"timeoutMs", 0},
            {"timeoutMs", 3_600_001}
          ] do
        assert {:error, -32_602, "Invalid params"} = write(Map.put(fit, name, value))
      end
    end
  end

  describe "file/read and file/upload" do
    test "fail where Matara has no object storage", ctx do
      wb = record(ctx)
      failed = {:error, -32_008, "Transfer failed", "Matara has no object storage"}

      assert ask("file/read", %{"workbenchId" => wb, "path" => "cat.png"}) == failed
      assert ask("file/upload", %{"workbenchId" => wb}) == failed
    end

    test "need a ready Workbench", ctx do
      assert ask("file/read", %{"workbenchId" => record(ctx, :creating), "path" => "cat.png"}) ==
               @unavailable

      assert ask("file/read", %{"workbenchId" => "nonsense", "path" => "cat.png"}) == @unknown
      assert ask("file/upload", %{"workbenchId" => record(ctx, :creating)}) == @unavailable
      assert ask("file/upload", %{"workbenchId" => "nonsense"}) == @unknown
    end

    test "refuse params that do not fit" do
      for {method, params} <- [
            {"file/read", %{"workbenchId" => "wb_1"}},
            {"file/read", %{"workbenchId" => "wb_1", "path" => ""}},
            {"file/read", %{"path" => "cat.png"}},
            {"file/upload", %{}},
            {"file/upload", %{"workbenchId" => 1}}
          ] do
        assert {:error, -32_602, "Invalid params"} = ask(method, params)
      end
    end
  end
end
