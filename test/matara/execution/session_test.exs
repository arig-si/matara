defmodule Matara.Execution.SessionTest do
  use ExUnit.Case, async: true

  alias ACP2.Background
  alias ACP2.BackgroundWork
  alias Matara.Execution.Session

  @facts %{ready?: true, first_prompt?: false, last_turn: :finished, system_in_prompt?: false}
  @first %{@facts | first_prompt?: true}
  @unfinished %{@facts | last_turn: :unfinished}
  @session %Session{system: "You are a Station Worker."}
  @in_work %{ended: false, state: "in_work", unread: 2}
  @view %{state: "in_work", request: "Count the ducks.", attachments: []}
  @stopped Map.put(@facts, :background, %Background{work: []})
  @owing %{ended: false, state: "in_work", unread: 0, open: 0, waiting_children: []}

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

  test "nudges a Worker that has not ended its handoff" do
    assert {:nudge, _move,
            "Your turn ended and your work item is still in handoff. " <>
              "Commit to it with commit_work_item, or push back with push_back."} =
             Session.next_turn(@session, @stopped, %{@owing | state: "in_handoff"}, nil)
  end

  test "nudges a Worker in work that waits for nothing" do
    assert {:nudge, _move,
            "Your turn ended and your work item has no result. You wait for nothing: " <>
              "no work item you created is open, no Ask of yours is open and no background task runs. " <>
              "Go on with the work and call return_result when you are done."} =
             Session.next_turn(@session, @stopped, @owing, nil)
  end

  test "nudges a Worker whose children wait for it, naming each" do
    children = [
      %{work_item_id: "wi_1", title: "Pack", state: "pushed_back"},
      %{work_item_id: "wi_2", title: "Ship", state: "in_review"}
    ]

    assert {:nudge, _move, prompt} =
             Session.next_turn(@session, @stopped, %{@owing | waiting_children: children}, nil)

    assert prompt == """
           Your turn ended and work items you created wait for you:
           - wi_1 (Pack) is pushed back: reply with amend_work_item.
           - wi_2 (Ship) is in review: call accept or reject.\
           """
  end

  test "waits when it cannot know that the Worker waits for nothing" do
    running = %Background{work: [%BackgroundWork{type: :terminal, terminal_id: "t1"}]}

    assert :wait = Session.next_turn(@session, %{@stopped | background: nil}, @owing, nil)
    assert :wait = Session.next_turn(@session, %{@stopped | background: running}, @owing, nil)
    assert :wait = Session.next_turn(@session, @stopped, %{@owing | open: 1}, nil)

    for state <- ~w(pushed_back paused in_review),
        do: assert(:wait = Session.next_turn(@session, @stopped, %{@owing | state: state}, nil))
  end

  test "nudges once for a move, until the Nudges are forgotten" do
    {:nudge, move, _prompt} = Session.next_turn(@session, @stopped, @owing, nil)
    session = Session.nudged(@session, move)

    assert :wait = Session.next_turn(session, @stopped, @owing, nil)

    child = %{work_item_id: "wi_1", title: "Pack", state: "in_review"}

    assert {:nudge, {:reply_to_children, [^child]}, _prompt} =
             Session.next_turn(session, @stopped, %{@owing | waiting_children: [child]}, nil)

    assert {:nudge, ^move, _prompt} =
             session |> Session.forget_nudges() |> Session.next_turn(@stopped, @owing, nil)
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
