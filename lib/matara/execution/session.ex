defmodule Matara.Execution.Session do
  @moduledoc "The functional representation of a session with the agent of a Work Item."

  alias Matara.Execution.Blockers
  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  def idle?(%{link: %{ready: ready}, turn: turn}), do: ready and turn == :idle

  def idle?(%{link: nil}), do: false

  def next_turn(%{retries: retries}, {:failed, cause}) when retries >= @retries,
    do: {:give_up, Blockers.gave_up(@retries + 1, cause)}

  def next_turn(%{retries: retries}, {:failed, _cause}), do: {:retry, retries + 1}

  def next_turn(_session, %{ended: true}), do: :done

  def next_turn(%{link: %{turns: 0, generation: 0}}, %{state: state})
      when state in @running_states, do: {:prompt, :opening}

  def next_turn(%{link: %{turns: 0}}, %{state: state}) when state in @running_states,
    do: {:prompt, :restarted}

  def next_turn(_session, %{state: state, unread: unread})
      when state in @running_states and is_integer(unread) and unread > 0,
      do: {:prompt, {:unread, unread}}

  def next_turn(_session, %{state: _state}), do: :wait

  def system_prompt(view), do: Prompts.system(view)

  def prompt({:unread, count}), do: Prompts.wake(count)
  def prompt({:failed, cause}), do: Prompts.continue_after(inspect(cause))

  def opening_prompt(%{link: %{system_in_prompt: true}, system: system}, prompt, view),
    do: system <> "\n\n" <> opening(prompt, view)

  def opening_prompt(_session, prompt, view), do: opening(prompt, view)

  defp opening(:opening, view), do: Prompts.first_prompt(view)
  defp opening(:restarted, _view), do: Prompts.restarted()

  def prompt_result({:ok, step}), do: {:started, step}
  def prompt_result({:error, :opening_sent}), do: :poll
  def prompt_result({:error, :busy}), do: :poll
  def prompt_result({:error, :too_large}), do: {:close, Blockers.message_too_large()}
end
