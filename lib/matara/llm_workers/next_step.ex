defmodule Matara.LlmWorkers.NextStep do
  @moduledoc "Decides the next step for an LLM Worker from its latest Turns, newest first, and the state of its Work Item."

  alias Matara.LlmWorkers.Turn

  @told_states ~w(in_handoff in_work)
  @max_failed_turns 4

  def max_failed_turns, do: @max_failed_turns

  def next(_turns, %{ended: true}), do: :wait
  def next(_turns, %{blocked: true}), do: :wait
  def next([%Turn{ended_at: nil} | _earlier], _wake), do: :wait

  def next(turns, %{state: state, unread: unread}) when state in @told_states,
    do: tell(turns, unread)

  def next(_turns, _wake), do: :wait

  defp tell([], _unread), do: {:prompt, :opening}
  defp tell([%Turn{outcome: :interrupted} | _earlier], _unread), do: {:prompt, :resumed}

  defp tell([%Turn{outcome: :failed} = turn | _earlier] = turns, _unread) do
    failed = turns |> Enum.take_while(&(&1.outcome == :failed)) |> length()
    if failed >= @max_failed_turns, do: {:give_up, turn}, else: {:retry, turn, failed}
  end

  defp tell(_turns, 0), do: :wait
  defp tell(_turns, unread), do: {:prompt, {:unread, unread}}
end
