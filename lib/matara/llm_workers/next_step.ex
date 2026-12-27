defmodule Matara.LlmWorkers.NextStep do
  @moduledoc "What to do next with an LLM Worker, given what its session last did and what its Work Item needs."

  @running_states ~w(in_handoff in_work)
  @retries 3

  def next(%{state: :ended}, _wake), do: :wait
  def next(%{state: :blocked}, %{ended: true}), do: :end
  def next(%{state: :blocked}, %{blocked: true}), do: :wait
  def next(%{state: :blocked}, _wake), do: :prepare
  def next(_llm_worker, %{ended: true}), do: :close
  def next(%{failure_reason: reason}, _wake) when is_binary(reason), do: :close
  def next(%{state: :preparing, session_version: 0}, _wake), do: :open_session

  def next(%{state: :stopped, failed_turns: 0} = llm_worker, %{state: state} = wake)
      when state in @running_states, do: prompt(llm_worker, wake)

  def next(_llm_worker, _wake), do: :wait

  defp prompt(%{opening: opening}, _wake) when not is_nil(opening), do: {:prompt, opening}
  defp prompt(_llm_worker, %{unread: 0}), do: :wait
  defp prompt(_llm_worker, %{unread: unread}), do: {:prompt, {:unread, unread}}

  def after_failed_turn(failed_turns, error) when failed_turns >= @retries,
    do: {:give_up, "gave_up", "The agent failed #{failed_turns + 1} Turns in a row: #{error}"}

  def after_failed_turn(failed_turns, _error), do: {:retry, failed_turns + 1}
end
