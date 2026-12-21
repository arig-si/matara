defmodule Matara.Execution.Turns do
  @moduledoc "When the agent of a Work Item is prompted again, as pure functions."

  alias Matara.Execution.Prompts

  @running_states ~w(in_handoff in_work)
  @retries 3

  def idle?(%{ready?: ready?, turn: turn}), do: ready? and turn == :idle

  def next(run, {:ok, wake}), do: after_wake(run, wake)

  def next(_run, {:error, reason}),
    do: {:fail, "The Work Item could not be read: #{inspect(reason)}"}

  defp after_wake(_run, %{ended: true}), do: :done

  defp after_wake(run, %{state: state, unread: unread}) when state in @running_states do
    cond do
      run.intro != nil -> :introduce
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
