defmodule Matara.Execution.Session do
  @moduledoc "The functional representation of a session with the agent of a Work Item."

  alias Matara.Execution.Blockers
  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  defstruct system: nil, retry: nil, retries: 0

  def new(view), do: %__MODULE__{system: Prompts.system(view)}

  def idle?(session, facts),
    do: facts.ready? and facts.last_turn != :running and session.retry == nil

  def next_turn(_session, _facts, %{ended: true}, _view), do: :done

  def next_turn(session, %{first_prompt?: true} = facts, %{state: state}, view)
      when state in @running_states, do: {:prompt, first_prompt(session, facts, view)}

  def next_turn(_session, %{last_turn: :unfinished}, %{state: state}, _view)
      when state in @running_states, do: {:prompt, Prompts.continue()}

  def next_turn(_session, _facts, %{state: state, unread: unread}, _view)
      when state in @running_states and is_integer(unread) and unread > 0,
      do: {:prompt, Prompts.wake(unread)}

  def next_turn(_session, _facts, %{state: _state}, _view), do: :wait

  def turn_ended(session, :ok), do: %{session | retries: 0}

  def turn_ended(%{retries: retries}, {:failed, cause}) when retries >= @retries,
    do: {:give_up, Blockers.gave_up(@retries + 1, cause)}

  def turn_ended(session, {:failed, cause}),
    do:
      {:retry,
       %{session | retry: Prompts.continue_after(inspect(cause)), retries: session.retries + 1}}

  def without_retry(session), do: %{session | retry: nil}

  def restarted(session), do: %{session | retry: nil, retries: 0}

  defp first_prompt(session, %{system_in_prompt?: true}, view),
    do: session.system <> "\n\n" <> Prompts.first_prompt(view)

  defp first_prompt(_session, _facts, view), do: Prompts.first_prompt(view)
end
