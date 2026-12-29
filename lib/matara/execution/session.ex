defmodule Matara.Execution.Session do
  @moduledoc "The functional representation of a session with the agent of a Work Item."

  alias Matara.Execution.Blockers
  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  defstruct system: nil, turn: :idle, retries: 0

  def new(view), do: %__MODULE__{system: Prompts.system(view)}

  def idle?(session, facts), do: facts.ready? and session.turn == :idle

  def next_turn(_session, _facts, %{ended: true}, _view), do: :done

  def next_turn(session, %{first_prompt?: true} = facts, %{state: state}, view)
      when state in @running_states, do: {:prompt, first_prompt(session, facts, view)}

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
  def rejoined(session, false), do: %{session | turn: :idle}

  def restarted(session), do: %{session | turn: :idle, retries: 0}

  defp prompt({:unread, count}), do: Prompts.wake(count)
  defp prompt({:failed, cause}), do: Prompts.continue_after(inspect(cause))

  defp first_prompt(session, %{system_in_prompt?: true} = facts, view),
    do: session.system <> "\n\n" <> first_prompt(facts, view)

  defp first_prompt(_session, facts, view), do: first_prompt(facts, view)

  defp first_prompt(%{restarted?: false}, view), do: Prompts.first_prompt(view)
  defp first_prompt(%{restarted?: true}, _view), do: Prompts.restarted()
end
