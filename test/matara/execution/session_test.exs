defmodule Matara.Execution.SessionTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Session

  @facts %{ready?: true, first_prompt?: false, system_in_prompt?: false}
  @first %{@facts | first_prompt?: true}
  @session %Session{system: "You are a Station Worker."}
  @in_work %{ended: false, state: "in_work", unread: 2}
  @view %{state: "in_work", request: "Count the ducks.", attachments: []}

  test "starts idle, with the Station and its work in the system prompt" do
    station = %{name: "Packing", title: "", job: "Pack the ducks.", prompt: ""}

    assert %Session{
             system:
               "You are the Station Worker of the Station Packing on a Matara Floor." <> rest,
             turn: :idle,
             retries: 0
           } = Session.new(%{station: station, stations: []})

    assert rest =~ "Your job: Pack the ducks."
  end

  test "knows when it is waiting for the agent" do
    assert Session.idle?(@session, @facts)
    refute Session.idle?(@session, %{@facts | ready?: false})
    refute Session.idle?(Session.prompt_sent(@session), @facts)
    refute Session.idle?(%{@session | turn: :retrying}, @facts)
  end

  test "ends when the Work Item has ended" do
    assert :done =
             Session.next_turn(
               @session,
               @facts,
               %{ended: true, state: "accepted", unread: 0},
               nil
             )
  end

  test "sends the Work Item as the first prompt" do
    assert {:prompt, "Count the ducks."} =
             Session.next_turn(@session, @first, @in_work, @view)

    assert {:prompt, "Count the ducks."} =
             Session.next_turn(@session, @first, %{@in_work | state: "in_handoff"}, @view)
  end

  test "tells an agent restarted in the middle of a Turn to continue" do
    session = Session.restarted(Session.prompt_sent(@session), true)

    assert Session.idle?(session, @facts)

    assert {:prompt,
            "Your agent was restarted while you were working, and your session was resumed. Continue where you stopped."} =
             Session.next_turn(session, @facts, %{@in_work | unread: 0}, nil)
  end

  test "still says continue after a second restart before it was said" do
    session = Session.restarted(Session.prompt_sent(@session), true)

    assert %Session{turn: :interrupted} = Session.restarted(session, false)
  end

  test "keeps continue until the Work Item is running" do
    session = Session.restarted(Session.prompt_sent(@session), true)

    for state <- ~w(in_review paused) do
      assert :wait = Session.next_turn(session, @facts, %{@in_work | state: state}, nil)
    end

    for state <- ~w(in_handoff in_work) do
      assert {:prompt, "Your agent was restarted" <> _rest} =
               Session.next_turn(session, @facts, %{@in_work | state: state}, nil)
    end
  end

  test "takes a failed Turn that waits for its retry as interrupted by a restart" do
    session = %{@session | turn: :retrying, retries: 2}

    assert %Session{turn: :interrupted, retries: 0} = Session.restarted(session, false)
  end

  test "does not say continue to an agent that has started a Turn by itself" do
    session = Session.restarted(Session.prompt_sent(@session), true)

    assert %Session{turn: :idle} = Session.unprompted_turn_started(session)

    assert %Session{turn: :retrying} =
             Session.unprompted_turn_started(%{@session | turn: :retrying})
  end

  test "puts the system prompt first when the Harness takes it in the prompt" do
    facts = %{@first | system_in_prompt?: true}

    assert {:prompt, "You are a Station Worker.\n\nCount the ducks."} =
             Session.next_turn(@session, facts, @in_work, @view)
  end

  test "prompts for what is unread" do
    assert {:prompt, prompt} = Session.next_turn(@session, @facts, @in_work, nil)
    assert prompt =~ "2 pending"
  end

  test "waits when nothing is unread or the Work Item is not running" do
    assert :wait = Session.next_turn(@session, @facts, %{@in_work | unread: 0}, nil)
    assert :wait = Session.next_turn(@session, @facts, %{@in_work | unread: nil}, nil)
    assert :wait = Session.next_turn(@session, @facts, %{@in_work | state: "in_review"}, nil)
    assert :wait = Session.next_turn(@session, @first, %{@in_work | state: "in_review"}, @view)
  end

  test "retries a failed Turn three times, then gives up" do
    assert {:retry, %Session{turn: :retrying, retries: 1}, prompt} =
             Session.turn_ended(@session, {:failed, :boom})

    assert prompt =~ "ended with an error: :boom."

    assert {:retry, %Session{retries: 3}, _prompt} =
             Session.turn_ended(%{@session | retries: 2}, {:failed, :boom})

    assert {:give_up, {:blocker, "gave_up", detail}} =
             Session.turn_ended(%{@session | retries: 3}, {:failed, :boom})

    assert detail =~ "4 Turns in a row"
  end

  test "a Turn that succeeds forgets the failed ones" do
    session = %{@session | turn: :prompting, retries: 2}

    assert %Session{turn: :idle, retries: 0} = Session.turn_ended(session, :ok)
  end

  test "is idle again when the retry is due, and still counts it" do
    session = %{@session | turn: :retrying, retries: 2}

    assert %Session{turn: :idle, retries: 2} = Session.retry_due(session)
  end

  test "takes up the Turn that is running when the agent is rejoined" do
    session = %{@session | retries: 1}

    assert %Session{turn: :prompting, retries: 1} = Session.rejoined(session, true)

    assert %Session{turn: :idle, retries: 1} =
             Session.rejoined(%{session | turn: :prompting}, false)

    assert %Session{turn: :interrupted} =
             Session.rejoined(%{session | turn: :interrupted}, false)
  end

  test "starts over when the agent is restarted between Turns, keeping the system prompt" do
    session = %{@session | retries: 2}

    assert %Session{system: "You are a Station Worker.", turn: :idle, retries: 0} =
             Session.restarted(session, false)
  end
end
