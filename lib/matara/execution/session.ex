defmodule Matara.Execution.Session do
  @moduledoc "Decides the next Turn of a session with the agent of a Work Item, from its ACP link."

  alias Matara.Execution.Acp
  alias Matara.Execution.Blockers
  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  def idle?(link), do: link.turn_state in [:idle, :interrupted] and Acp.free?(link)

  def next_turn(_link, _system, %{ended: true}, _view), do: :done

  def next_turn(%{turns: 0} = link, system, %{state: state}, view) when state in @running_states,
    do: {:prompt, first_prompt(link, system, view)}

  def next_turn(%{turn_state: :interrupted}, _system, %{state: state}, _view)
      when state in @running_states, do: {:prompt, Prompts.continue()}

  def next_turn(_link, _system, %{state: state, unread: unread}, _view)
      when state in @running_states and is_integer(unread) and unread > 0,
      do: {:prompt, Prompts.wake(unread)}

  def next_turn(_link, _system, %{state: _state}, _view), do: :wait

  def after_failure(%{failed_turns: failed, turn_failure: failure}) when failed > @retries,
    do: {:give_up, Blockers.gave_up(failed, failure)}

  def after_failure(%{turn_failure: failure}), do: {:retry, Prompts.continue_after(failure)}

  defp first_prompt(%{system_in_prompt: true}, system, view),
    do: system <> "\n\n" <> Prompts.first_prompt(view)

  defp first_prompt(_link, _system, view), do: Prompts.first_prompt(view)
end
