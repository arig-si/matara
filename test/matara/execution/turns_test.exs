defmodule Matara.Execution.TurnsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Turns

  @idle %{ready?: true, turn: :idle, intro: nil}

  test "knows when it is waiting for the agent" do
    assert Turns.idle?(@idle)
    refute Turns.idle?(%{@idle | turn: :prompting})
    refute Turns.idle?(%{@idle | ready?: false})
  end

  test "ends when the Work Item has ended" do
    assert :done = Turns.next(@idle, {:ok, %{ended: true, state: "accepted", unread: 0}})
  end

  test "introduces the agent first, then prompts for what is unread" do
    wake = {:ok, %{ended: false, state: "in_work", unread: 2}}
    assert :introduce = Turns.next(%{@idle | intro: :first}, wake)
    assert {:prompt, text} = Turns.next(@idle, wake)
    assert text =~ "2 pending"
  end

  test "waits when nothing is unread or the Work Item is not running" do
    assert :idle = Turns.next(@idle, {:ok, %{ended: false, state: "in_work", unread: 0}})
    assert :idle = Turns.next(@idle, {:ok, %{ended: false, state: "in_review", unread: 5}})
  end

  test "fails when the Work Item cannot be read" do
    assert {:fail, detail} = Turns.next(@idle, {:error, :not_found})
    assert detail =~ "could not be read"
  end

  test "retries a failed Turn three times, then gives up" do
    assert {:continue, 0} = Turns.after_turn(2, :ok)
    assert {:retry, 1, text, 1} = Turns.after_turn(0, {:failed, :boom})
    assert text =~ "ended with an error"
    assert {:retry, 3, _text, 3} = Turns.after_turn(2, {:failed, :boom})
    assert {:give_up, detail} = Turns.after_turn(3, {:failed, :boom})
    assert detail =~ "4 Turns in a row"
  end
end
