defmodule Matara.Execution.SessionTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Session

  @facts %{ready?: true, first_prompt?: false, last_turn: :finished, system_in_prompt?: false}
  @first %{@facts | first_prompt?: true}
  @unfinished %{@facts | last_turn: :unfinished}
  @session %Session{system: "You are a Station Worker."}
  @in_work %{ended: false, state: "in_work", unread: 2}
  @view %{state: "in_work", request: "Count the ducks.", attachments: []}

  test "starts idle, with the Station and its work in the system prompt" do
    station = %{name: "Packing", title: "", job: "Pack the ducks.", prompt: ""}

    assert %Session{
             system:
               "You are the Station Worker of the Station Packing on a Matara Floor." <> rest,
             retry: nil,
             retries: 0
           } = Session.new(%{station: station, stations: []})

    assert rest =~ "Your job: Pack the ducks."
  end

  test "knows when it is waiting for the agent" do
    assert Session.idle?(@session, @facts)
    refute Session.idle?(@session, %{@facts | ready?: false})
    refute Session.idle?(@session, %{@facts | last_turn: :running})
    refute Session.idle?(%{@session | retry: "Continue."}, @facts)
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

  test "tells an agent whose last Turn is unfinished to continue" do
    assert {:prompt, "Your last turn stopped before it was finished. Continue where you stopped."} =
             Session.next_turn(@session, @unfinished, %{@in_work | unread: 0}, nil)
  end

  test "keeps continue until the Work Item is running" do
    for state <- ~w(in_review paused) do
      assert :wait = Session.next_turn(@session, @unfinished, %{@in_work | state: state}, nil)
    end

    for state <- ~w(in_handoff in_work) do
      assert {:prompt, "Your last turn stopped" <> _rest} =
               Session.next_turn(@session, @unfinished, %{@in_work | state: state}, nil)
    end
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
    assert {:retry, %Session{retry: prompt, retries: 1}} =
             Session.turn_ended(@session, {:failed, :boom})

    assert prompt =~ "ended with an error: :boom."

    assert {:retry, %Session{retries: 3}} =
             Session.turn_ended(%{@session | retries: 2}, {:failed, :boom})

    assert {:give_up, {:blocker, "gave_up", detail}} =
             Session.turn_ended(%{@session | retries: 3}, {:failed, :boom})

    assert detail =~ "4 Turns in a row"
  end

  test "a Turn that succeeds forgets the failed ones" do
    assert %Session{retries: 0} = Session.turn_ended(%{@session | retries: 2}, :ok)
  end

  test "is idle again when the retry is due, and still counts it" do
    session = %{@session | retry: "Continue.", retries: 2}

    assert %Session{retry: nil, retries: 2} = Session.without_retry(session)
  end

  test "starts over when the agent is restarted, keeping the system prompt" do
    session = %{@session | retry: "Continue.", retries: 2}

    assert %Session{system: "You are a Station Worker.", retry: nil, retries: 0} =
             Session.restarted(session)
  end
end
