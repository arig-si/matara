defmodule Matara.Execution.Session do
  @moduledoc "The functional representation of a session with the agent of a Work Item."

  alias Matara.Execution.Blockers
  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  defstruct system: nil, turn: :idle, retries: 0

  def new(view), do: %__MODULE__{system: Prompts.system(view)}

  def idle?(session, facts), do: facts.ready? and session.turn in [:idle, :interrupted]

  def next_turn(_session, _facts, %{ended: true}, _view), do: :done

  def next_turn(session, %{first_prompt?: true} = facts, %{state: state}, view)
      when state in @running_states, do: {:prompt, first_prompt(session, facts, view)}

  def next_turn(%{turn: :interrupted}, _facts, %{state: state}, _view)
      when state in @running_states, do: {:prompt, Prompts.continue()}

  def next_turn(_session, _facts, %{state: state, unread: unread}, _view)
      when state in @running_states and is_integer(unread) and unread > 0,
      do: {:prompt, prompt({:unread, unread})}

  def next_turn(_session, _facts, %{state: _state}, _view), do: :wait

  def prompt_sent(session), do: %{session | turn: :prompting}

  def turn_ended(session, :ok), do: %{session | turn: :idle, retries: 0}

  def turn_ended(%{retries: retries}, {:failed, cause}) when retries >= @retries,
    do: {:give_up, Blockers.gave_up(@retries + 1, cause)}

  def turn_ended(session, {:failed, _cause} = failed),
    do: {:retry, %{session | turn: :retrying, retries: session.retries + 1}, prompt(failed)}

  def retry_due(session), do: %{session | turn: :idle}

  def rejoined(session, true), do: %{session | turn: :prompting}
  def rejoined(%{turn: :interrupted} = session, false), do: session
  def rejoined(session, false), do: %{session | turn: :idle}

  def restarted(%{turn: turn} = session, interrupted?)
      when interrupted? or turn in [:interrupted, :retrying],
      do: %{session | turn: :interrupted, retries: 0}

  def restarted(session, false), do: %{session | turn: :idle, retries: 0}

  def unprompted_turn_started(%{turn: :interrupted} = session), do: %{session | turn: :idle}
  def unprompted_turn_started(session), do: session

  defp prompt({:unread, count}), do: Prompts.wake(count)
  defp prompt({:failed, cause}), do: Prompts.continue_after(inspect(cause))

  defp first_prompt(session, %{system_in_prompt?: true}, view),
    do: session.system <> "\n\n" <> Prompts.first_prompt(view)

  defp first_prompt(_session, _facts, view), do: Prompts.first_prompt(view)
end
