defmodule Matara.Execution.TurnsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Turns

  @idle %{link: %{handshake_state: :done, turns: 1}, turn: :idle}

  test "knows when it is waiting for the agent" do
    assert Turns.idle?(@idle)
    refute Turns.idle?(%{@idle | turn: :prompting})
    refute Turns.idle?(%{@idle | link: %{handshake_state: :initializing, turns: 1}})
  end

  test "ends when the Work Item has ended" do
    assert :done = Turns.next(@idle, {:ok, %{ended: true, state: "accepted", unread: 0}})
  end

  test "sends the opening prompt first, then prompts for what is unread" do
    wake = {:ok, %{ended: false, state: "in_work", unread: 2}}

    assert :opening_prompt =
             Turns.next(%{@idle | link: %{handshake_state: :done, turns: 0}}, wake)

    assert {:prompt, text} = Turns.next(@idle, wake)
    assert text =~ "2 pending"
  end

  test "waits when nothing is unread or the Work Item is not running" do
    assert :idle = Turns.next(@idle, {:ok, %{ended: false, state: "in_work", unread: 0}})
    assert :idle = Turns.next(@idle, {:ok, %{ended: false, state: "in_review", unread: 5}})
  end

  test "tries again when the Work Item cannot be read" do
    assert :read_failed = Turns.next(@idle, {:error, :not_found})
  end

  test "retries a failed Turn three times, then gives up" do
    assert {:continue, 0} = Turns.after_turn(2, :ok)
    assert {:retry, 1, text, 1} = Turns.after_turn(0, {:failed, :boom})
    assert text =~ "ended with an error"
    assert {:retry, 3, _text, 3} = Turns.after_turn(2, {:failed, :boom})
    assert {:give_up, {:blocker, "gave_up", detail}} = Turns.after_turn(3, {:failed, :boom})
    assert detail =~ "4 Turns in a row"
  end

  test "what happens to a prompt that was refused" do
    assert {:started, :step} = Turns.prompt_result({:ok, :step})
    assert :poll = Turns.prompt_result({:error, :busy})
    assert :poll = Turns.prompt_result({:error, :opening_sent})
    assert {:close, {:blocker, "agent_failed", _}} = Turns.prompt_result({:error, :too_large})
  end
end
