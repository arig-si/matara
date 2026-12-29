defmodule Matara.Execution.SessionTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.Session

  @idle %{link: %{ready: true}, turn: :idle}
  @session %{
    link: %{turns: 1, generation: 0, system_in_prompt: false},
    system: "You are a Station Worker.",
    retries: 0
  }
  @in_work %{ended: false, state: "in_work", unread: 2}
  @view %{state: "in_work", request: "Count the ducks.", attachments: []}

  test "knows when it is waiting for the agent" do
    assert Session.idle?(@idle)
    refute Session.idle?(%{@idle | turn: :prompting})
    refute Session.idle?(%{@idle | link: %{ready: false}})
    refute Session.idle?(%{@idle | link: nil})
  end

  test "ends when the Work Item has ended" do
    assert :done = Session.next_turn(@session, %{ended: true, state: "accepted", unread: 0})
  end

  test "sends the opening prompt first" do
    session = put_in(@session.link.turns, 0)

    assert {:prompt, :opening} = Session.next_turn(session, @in_work)

    assert {:prompt, :opening} =
             Session.next_turn(session, %{@in_work | state: "in_handoff"})
  end

  test "tells a restarted agent that it was restarted" do
    session = put_in(@session.link, %{turns: 0, generation: 1})

    assert {:prompt, :restarted} = Session.next_turn(session, @in_work)
  end

  test "prompts for what is unread" do
    assert {:prompt, {:unread, 2}} = Session.next_turn(@session, @in_work)
  end

  test "waits when nothing is unread or the Work Item is not running" do
    assert :wait = Session.next_turn(@session, %{@in_work | unread: 0})
    assert :wait = Session.next_turn(@session, %{@in_work | unread: nil})
    assert :wait = Session.next_turn(@session, %{@in_work | state: "in_review"})

    session = put_in(@session.link.turns, 0)
    assert :wait = Session.next_turn(session, %{@in_work | state: "in_review"})
  end

  test "retries a failed Turn three times, then gives up" do
    assert {:retry, 1} = Session.next_turn(@session, {:failed, :boom})
    assert {:retry, 3} = Session.next_turn(%{@session | retries: 2}, {:failed, :boom})

    assert {:give_up, {:blocker, "gave_up", detail}} =
             Session.next_turn(%{@session | retries: 3}, {:failed, :boom})

    assert detail =~ "4 Turns in a row"
  end

  test "describes the Station and its work in the system prompt" do
    station = %{name: "Packing", title: "", job: "Pack the ducks.", prompt: ""}

    assert "You are the Station Worker of the Station Packing on a Matara Floor." <> rest =
             Session.system_prompt(%{station: station, stations: []})

    assert rest =~ "Your job: Pack the ducks."
  end

  test "says what is unread and what made a Turn fail" do
    assert Session.prompt({:unread, 2}) =~ "2 pending"
    assert Session.prompt({:failed, :boom}) =~ "ended with an error: :boom."
  end

  test "opens with the Work Item, or with the news of a restart" do
    assert "Count the ducks." = Session.opening_prompt(@session, :opening, @view)
    assert Session.opening_prompt(@session, :restarted, @view) =~ "Your agent was restarted"
  end

  test "puts the system text first when the Harness takes it in the prompt" do
    session = put_in(@session.link.system_in_prompt, true)

    assert "You are a Station Worker.\n\nCount the ducks." =
             Session.opening_prompt(session, :opening, @view)

    assert "You are a Station Worker.\n\nYour agent was restarted" <> _rest =
             Session.opening_prompt(session, :restarted, @view)
  end

  test "what happens to a prompt that was refused" do
    assert {:started, :step} = Session.prompt_result({:ok, :step})
    assert :poll = Session.prompt_result({:error, :busy})
    assert :poll = Session.prompt_result({:error, :opening_sent})
    assert {:close, {:blocker, "agent_failed", _}} = Session.prompt_result({:error, :too_large})
  end
end
