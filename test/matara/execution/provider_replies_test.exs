defmodule Matara.Execution.ProviderRepliesTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.ProviderReplies
  alias Matara.WorkbenchProviders.ProviderError

  @ctx %{workbench_id: "wb_1", mode: :fresh, attempts: 0, silences: 0, relist?: false}

  defp listed(state, message \\ nil),
    do: {:ok, [%{id: "other", state: :ready}, %{id: "wb_1", state: state, message: message}]}

  describe "create" do
    test "is followed by a list when it was asked again" do
      assert {:next, :listing, relist?: false} =
               ProviderReplies.reply(:creating, :create, :ok, %{@ctx | relist?: true})

      assert {:next, :awaiting_ready, []} = ProviderReplies.reply(:creating, :create, :ok, @ctx)
    end

    test "is asked again, and listed after, when the connection is not there" do
      assert {:retry, relist?: true} =
               ProviderReplies.reply(:creating, :create, {:error, :not_connected}, @ctx)
    end

    test "blocks when the provider refuses" do
      error = %ProviderError{code: -32_002, message: "No capacity"}

      assert {:close, {:blocker, "workbench_failed", detail}} =
               ProviderReplies.reply(:creating, :create, {:error, error}, @ctx)

      assert detail =~ "could not be created"
    end
  end

  describe "list" do
    test "reads the state of the Workbench" do
      assert {:next, :preparing, []} =
               ProviderReplies.reply(:listing, :list, listed(:ready), @ctx)

      assert {:next, :awaiting_ready, []} =
               ProviderReplies.reply(:listing, :list, listed(:creating), @ctx)

      assert {:close, {:blocker, "workbench_failed", "no disk"}} =
               ProviderReplies.reply(:listing, :list, listed(:failed, "no disk"), @ctx)

      assert {:close, {:blocker, "workbench_failed", "The Workbench failed."}} =
               ProviderReplies.reply(:listing, :list, listed(:failed), @ctx)
    end

    test "replaces a Workbench the provider does not have" do
      assert :replace = ProviderReplies.reply(:listing, :list, {:ok, []}, @ctx)
    end
  end

  describe "an error" do
    test "waits out a missing connection" do
      assert {:retry, []} =
               ProviderReplies.reply(:starting_harness, :start_agent, {:error, :timeout}, @ctx)
    end

    test "replaces a Workbench the provider does not know" do
      error = %ProviderError{code: -32_004, message: "Unknown Workbench"}

      assert :replace =
               ProviderReplies.reply(:starting_harness, :start_agent, {:error, error}, @ctx)
    end

    test "blocks on an agent that could not be started" do
      error = %ProviderError{code: -32_003, message: "Unsupported Harness"}

      assert {:close, {:blocker, "harness_start_failed", _}} =
               ProviderReplies.reply(:starting_harness, :start_agent, {:error, error}, @ctx)
    end

    test "gives a refusal three tries" do
      error = %ProviderError{code: -32_603, message: "Internal error"}

      assert {:retry, attempts: 1} =
               ProviderReplies.reply(:stopping, :stop_agent, {:error, error}, @ctx)

      assert {:retry, attempts: 2} =
               ProviderReplies.reply(:stopping, :stop_agent, {:error, error}, %{
                 @ctx
                 | attempts: 1
               })

      assert {:close, {:blocker, "harness_failed", _}} =
               ProviderReplies.reply(:stopping, :stop_agent, {:error, error}, %{
                 @ctx
                 | attempts: 2
               })
    end
  end

  describe "attach" do
    test "begins the handshake of a fresh agent with no history" do
      assert :begin_handshake = ProviderReplies.reply(:attaching, :attach, {:ok, 0}, @ctx)
    end

    test "restarts a fresh agent that has history" do
      assert {:restart, :stop} = ProviderReplies.reply(:attaching, :attach, {:ok, 4}, @ctx)
    end

    test "rejoins a running agent" do
      assert {:rejoin, 7} =
               ProviderReplies.reply(:attaching, :attach, {:ok, 7}, %{@ctx | mode: :rejoin})
    end

    test "restarts an agent that is unknown without stopping it, and one whose messages are gone with a stop" do
      unknown = %ProviderError{code: -32_005, message: "Unknown agent"}
      gone = %ProviderError{code: -32_006, message: "Messages gone"}

      assert {:restart, :no_stop} =
               ProviderReplies.reply(:attaching, :attach, {:error, unknown}, @ctx)

      assert {:restart, :stop} = ProviderReplies.reply(:attaching, :attach, {:error, gone}, @ctx)
    end
  end

  describe "destroy" do
    test "is done when answered or when the Workbench is gone" do
      assert :destroyed = ProviderReplies.reply(:closing, :destroy, :ok, @ctx)

      gone = %ProviderError{code: -32_004, message: "Unknown Workbench"}
      assert :destroyed = ProviderReplies.reply(:closing, :destroy, {:error, gone}, @ctx)
    end

    test "is asked again when it fails" do
      assert {:retry_destroy, :timeout} =
               ProviderReplies.reply(:closing, :destroy, {:error, :timeout}, @ctx)
    end
  end

  test "a reply that does not belong to the state is ignored" do
    assert :ignore = ProviderReplies.reply(:attached, :create, :ok, @ctx)
    assert :ignore = ProviderReplies.reply(:creating, :destroy, :ok, @ctx)
  end

  describe "silence" do
    test "on create is counted, and the third blocks" do
      assert {:retry, silences: 1, relist?: true} = ProviderReplies.silence(:create, @ctx)

      assert {:retry, silences: 2, relist?: true} =
               ProviderReplies.silence(:create, %{@ctx | silences: 1})

      assert {:close, {:blocker, "workbench_failed", _}} =
               ProviderReplies.silence(:create, %{@ctx | silences: 2})
    end

    test "on destroy is asked again" do
      assert {:retry, []} = ProviderReplies.silence(:destroy, %{@ctx | silences: 50})
    end

    test "on anything else is asked again, never blocked on" do
      for kind <- [:list, :start_agent, :attach, :stop_agent] do
        assert {:ask_again, []} = ProviderReplies.silence(kind, %{@ctx | silences: 50})
      end
    end
  end

  describe "an Extension Hook" do
    @hook Map.put(@ctx, :step, "Extension a.b")

    defp hook(reply), do: ProviderReplies.reply(:setting_up, :prepare, reply, @hook)

    test "is done when the Extension answers" do
      assert :step_done = hook({:ok, %{}})
    end

    test "counts a drop when the connection is lost" do
      assert :extension_dropped = hook({:error, :not_connected})
    end

    test "fails with the reason" do
      for {reply, why} <- [
            {{:error, {:refused, -32_603, "no"}}, "no"},
            {{:error, {:refused, -32_603, nil}}, "the Extension answered with error -32603"},
            {{:error, :timeout}, "no answer within 60 minutes"},
            {{:error, :too_large}, "the request to the Extension is too large"}
          ] do
        detail = "Setup failed at Extension a.b: " <> why
        assert {:close, {:blocker, "setup_failed", ^detail}} = hook(reply)
      end

      assert {:close, {:blocker, "setup_failed", "Setup failed at Extension a.b: no answer" <> _}} =
               ProviderReplies.silence(:prepare, @hook)
    end
  end

  describe "a step of Setup" do
    @step Map.put(@ctx, :step, "the step")

    defp ran(reply), do: ProviderReplies.reply(:setting_up, :setup, reply, @step)

    defp failed(reply) do
      assert {:close, {:blocker, "setup_failed", "Setup failed at the step: " <> why}} =
               ran(reply)

      why
    end

    defp exited(code, stderr), do: {:ok, %{exit_code: code, stdout: "", stderr: stderr}}

    test "is done when its command exits with 0" do
      assert :step_done = ran(exited(0, "warning"))
    end

    test "fails with the last lines of stderr" do
      lines = Enum.map_join(1..30, "\n", &"line #{&1}")
      assert failed(exited(2, lines <> "\n")) =~ ~r/\Aline 11\n.*line 30\z/s
      assert failed(exited(2, String.duplicate("a", 5_000) <> "z")) =~ ~r/\Aa{1799}z\z/
      assert failed(exited(2, "a\0b")) == "ab"
      assert failed(exited(2, "")) == "the command exited with code 2"
    end

    test "fails with the provider's message" do
      error = %ProviderError{code: -32_007, message: "Command timed out"}
      assert failed({:error, error}) == "Command timed out"
      assert failed({:error, %{error | message: "a\0b"}}) == "ab"

      assert failed({:error, %ProviderError{code: -32_603, message: nil}}) ==
               "the Workbench Provider answered with error -32603"
    end

    test "says in words why the answer could not be used" do
      assert failed({:error, :invalid_response}) ==
               "the Workbench Provider's answer was not valid"

      assert failed({:error, :invalid_request}) ==
               "the command could not be sent to the Workbench Provider"
    end

    test "fails when the provider stays silent" do
      assert {:close, {:blocker, "setup_failed", "Setup failed at the step: Command timed out"}} =
               ProviderReplies.silence(:setup, @step)
    end

    test "starts over when the connection is lost" do
      assert :start_over = ran({:error, :not_connected})
      assert :start_over = ran({:error, :timeout})
    end

    test "replaces a Workbench the provider does not know" do
      assert :replace = ran({:error, %ProviderError{code: -32_004, message: "Unknown Workbench"}})
    end
  end
end
