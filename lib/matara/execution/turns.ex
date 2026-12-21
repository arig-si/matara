defmodule Matara.Execution.Turns do
  @moduledoc "When the agent of a Work Item is prompted again, as pure functions."

  alias Matara.Execution.Blockers
  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  def idle?(%{record: %{handshake_state: state}, turn: turn}),
    do: state == :done and turn == :idle

  def idle?(%{record: nil}), do: false

  def next(run, {:ok, wake}), do: after_wake(run, wake)

  def next(_run, {:error, _reason}), do: :read_failed

  defp after_wake(_run, %{ended: true}), do: :done

  defp after_wake(run, %{state: state, unread: unread}) when state in @running_states do
    cond do
      run.record.turns == 0 -> :introduce
      is_integer(unread) and unread > 0 -> {:prompt, Prompts.wake(unread)}
      true -> :idle
    end
  end

  defp after_wake(_run, %{state: _state}), do: :idle

  def after_turn(_retries, :ok), do: {:continue, 0}

  def after_turn(retries, {:failed, cause}) when retries >= @retries,
    do: {:give_up, Blockers.gave_up(@retries + 1, cause)}

  def after_turn(retries, {:failed, cause}),
    do: {:retry, retries + 1, Prompts.continue_after(inspect(cause)), retries + 1}

  def prompt_result({:ok, step}), do: {:started, step}
  def prompt_result({:error, :already_introduced}), do: :poll
  def prompt_result({:error, :busy}), do: :poll
  def prompt_result({:error, :too_large}), do: {:close, Blockers.message_too_large()}
end
