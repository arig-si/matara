defmodule Matara.Execution.Turns do
  @moduledoc "When the agent of a Work Item is prompted again, as pure functions."

  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  def idle?(%{record: %{phase: phase}, turn: turn}), do: phase == :ready and turn == :idle
  def idle?(%{record: nil}), do: false

  def next(run, {:ok, wake}), do: after_wake(run, wake)

  def next(_run, {:error, _reason}), do: :read_failed

  defp after_wake(_run, %{ended: true}), do: :done

  defp after_wake(run, %{state: state, unread: unread}) when state in @running_states do
    cond do
      run.record.intro != nil -> :introduce
      is_integer(unread) and unread > 0 -> {:prompt, Prompts.wake(unread)}
      true -> :idle
    end
  end

  defp after_wake(_run, %{state: _state}), do: :idle

  def after_turn(_retries, :ok), do: {:continue, 0}

  def after_turn(retries, {:failed, cause}) when retries >= @retries,
    do: {:give_up, "The agent failed #{@retries + 1} Turns in a row: #{inspect(cause)}"}

  def after_turn(retries, {:failed, cause}),
    do: {:retry, retries + 1, Prompts.continue_after(inspect(cause)), retries + 1}
end
