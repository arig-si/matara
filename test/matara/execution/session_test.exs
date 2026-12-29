defmodule Matara.Execution.SessionTest do
  use ExUnit.Case, async: true

  alias ACP2.Client
  alias Matara.Execution.AcpLink
  alias Matara.Execution.Session

  @system "You are a Station Worker."
  @link %AcpLink{ready: true, client: %Client{}, turns: 1}
  @new %{@link | turns: 0}
  @interrupted %{@link | turn_state: :interrupted}
  @in_work %{ended: false, state: "in_work", unread: 2}
  @view %{state: "in_work", request: "Count the ducks.", attachments: []}

  test "knows when it is waiting for the agent" do
    assert Session.idle?(@link)
    assert Session.idle?(@interrupted)
    refute Session.idle?(%{@link | ready: false})
    refute Session.idle?(%{@link | turn_state: :prompting})
    refute Session.idle?(%{@link | turn_state: :failed})
    refute Session.idle?(%{@link | client: %Client{state: :running}})
  end

  test "ends when the Work Item has ended" do
    ended = %{ended: true, state: "accepted", unread: 0}
    assert :done = Session.next_turn(@link, @system, ended, nil)
  end

  test "sends the Work Item as the first prompt" do
    for state <- ~w(in_handoff in_work) do
      assert {:prompt, "Count the ducks."} =
               Session.next_turn(@new, @system, %{@in_work | state: state}, @view)
    end
  end

  test "puts the system prompt first when the Harness takes it in the prompt" do
    assert {:prompt, "You are a Station Worker.\n\nCount the ducks."} =
             Session.next_turn(%{@new | system_in_prompt: true}, @system, @in_work, @view)
  end

  test "tells an agent restarted in the middle of a Turn to continue" do
    assert {:prompt,
            "Your agent was restarted while you were working, and your session was resumed. Continue where you stopped."} =
             Session.next_turn(@interrupted, @system, %{@in_work | unread: 0}, nil)
  end

  test "keeps continue until the Work Item is running" do
    for state <- ~w(in_review paused) do
      assert :wait = Session.next_turn(@interrupted, @system, %{@in_work | state: state}, nil)
    end

    for state <- ~w(in_handoff in_work) do
      assert {:prompt, "Your agent was restarted" <> _rest} =
               Session.next_turn(@interrupted, @system, %{@in_work | state: state}, nil)
    end
  end

  test "prompts for what is unread" do
    assert {:prompt, prompt} = Session.next_turn(@link, @system, @in_work, nil)
    assert prompt =~ "2 pending"
  end

  test "waits when nothing is unread or the Work Item is not running" do
    in_review = %{@in_work | state: "in_review"}

    assert :wait = Session.next_turn(@link, @system, %{@in_work | unread: 0}, nil)
    assert :wait = Session.next_turn(@link, @system, %{@in_work | unread: nil}, nil)
    assert :wait = Session.next_turn(@link, @system, in_review, nil)
    assert :wait = Session.next_turn(@new, @system, in_review, @view)
  end

  test "retries a failed Turn three times, then gives up" do
    failed = %{@link | turn_state: :failed, turn_failure: ":boom"}

    for turns <- 1..3 do
      assert {:retry, prompt} = Session.after_failure(%{failed | failed_turns: turns})
      assert prompt =~ "ended with an error: :boom."
    end

    assert {:give_up, {:blocker, "gave_up", "The agent failed 4 Turns in a row: :boom"}} =
             Session.after_failure(%{failed | failed_turns: 4})
  end
end
