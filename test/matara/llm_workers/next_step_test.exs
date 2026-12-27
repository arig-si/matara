defmodule Matara.LlmWorkers.NextStepTest do
  use ExUnit.Case, async: true

  alias Matara.LlmWorkers.LlmWorker
  alias Matara.LlmWorkers.NextStep

  @stopped %LlmWorker{state: :stopped, session_version: 3}
  @wake %{ended: false, blocked: false, state: "in_work", unread: 0}

  test "closes the session of a Work Item that has ended, whatever the LLM Worker does" do
    for state <- [:preparing, :stopped, :in_turn],
        do: assert(:close = NextStep.next(%{@stopped | state: state}, %{@wake | ended: true}))

    assert :end = NextStep.next(%{@stopped | state: :blocked}, %{@wake | ended: true})
    assert :wait = NextStep.next(%{@stopped | state: :ended}, %{@wake | ended: true})
  end

  test "asks for a session until it hears from it" do
    assert :open_session = NextStep.next(%LlmWorker{state: :preparing}, @wake)
    assert :wait = NextStep.next(%{@stopped | state: :preparing}, @wake)
  end

  test "says the first thing first, then prompts for what is unread" do
    assert {:prompt, :first} =
             NextStep.next(%{@stopped | opening: :first}, %{@wake | unread: 2})

    assert {:prompt, :restarted} = NextStep.next(%{@stopped | opening: :restarted}, @wake)
    assert {:prompt, {:unread, 2}} = NextStep.next(@stopped, %{@wake | unread: 2})
  end

  test "waits in a Turn, with nothing unread, and while the Work Item is not running" do
    assert :wait = NextStep.next(%{@stopped | state: :in_turn}, %{@wake | unread: 2})
    assert :wait = NextStep.next(@stopped, @wake)

    assert :wait =
             NextStep.next(%{@stopped | opening: :first}, %{@wake | state: "in_review", unread: 5})
  end

  test "leaves a failed Turn to its retry, and closes the session once it gave up" do
    assert :wait = NextStep.next(%{@stopped | failed_turns: 1}, %{@wake | unread: 2})
    assert :close = NextStep.next(%{@stopped | failure_reason: "gave_up"}, @wake)
  end

  test "prepares again once its Blocker is cleared" do
    assert :wait = NextStep.next(%{@stopped | state: :blocked}, %{@wake | blocked: true})
    assert :prepare = NextStep.next(%{@stopped | state: :blocked}, @wake)
  end

  test "retries a failed Turn three times, then gives up" do
    assert {:retry, 1} = NextStep.after_failed_turn(0, "boom")
    assert {:retry, 3} = NextStep.after_failed_turn(2, "boom")

    assert {:give_up, "gave_up", "The agent failed 4 Turns in a row: boom"} =
             NextStep.after_failed_turn(3, "boom")
  end
end
