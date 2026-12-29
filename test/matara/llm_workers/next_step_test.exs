defmodule Matara.LlmWorkers.NextStepTest do
  use ExUnit.Case, async: true

  alias Matara.LlmWorkers.NextStep
  alias Matara.LlmWorkers.Turn

  @wake %{state: "in_work", unread: 0, ended: false, blocked: false}

  defp turn(outcome), do: %Turn{ended_at: DateTime.utc_now(), outcome: outcome}

  test "an LLM Worker without a Turn gets the opening prompt" do
    assert {:prompt, :opening} = NextStep.next([], @wake)
    assert {:prompt, :opening} = NextStep.next([], %{@wake | state: "in_handoff", unread: 2})
  end

  test "an LLM Worker gets no prompt during its Turn" do
    assert :wait = NextStep.next([%Turn{ended_at: nil}], %{@wake | unread: 1})
  end

  test "after a Turn it is prompted only about unread inbox entries" do
    assert :wait = NextStep.next([turn(:done)], @wake)
    assert {:prompt, {:unread, 2}} = NextStep.next([turn(:done)], %{@wake | unread: 2})
  end

  test "it gets no prompt while its Work Item waits for someone else or has ended" do
    for wake <- [
          %{@wake | state: "pushed_back"},
          %{@wake | state: "in_review"},
          %{@wake | state: "paused"},
          %{@wake | blocked: true},
          %{@wake | state: "accepted", ended: true}
        ],
        turns <- [[], [turn(:done)], [turn(:failed)]],
        do: assert(:wait = NextStep.next(turns, %{wake | unread: 1}))
  end

  test "an interrupted Turn is followed by a prompt to continue" do
    assert {:prompt, :resumed} = NextStep.next([turn(:interrupted), turn(:done)], @wake)
  end

  test "a failed Turn is tried again, and the fourth in a row is the last" do
    failed = turn(:failed)
    assert {:retry, ^failed, 1} = NextStep.next([failed], @wake)
    assert {:retry, ^failed, 1} = NextStep.next([failed, turn(:done), failed], @wake)
    assert {:retry, ^failed, 3} = NextStep.next([failed, failed, failed], @wake)
    assert {:give_up, ^failed} = NextStep.next([failed, failed, failed, failed], @wake)
  end
end
