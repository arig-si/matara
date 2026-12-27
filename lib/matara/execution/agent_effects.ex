defmodule Matara.Execution.AgentEffects do
  @moduledoc "What each effect of an ACP step asks an LLM Worker to do."

  alias Matara.Execution.Blockers

  def command(:ready), do: :agent_ready
  def command(:unprompted_started), do: :start_unprompted_turn
  def command(:unprompted_ended), do: :end_unprompted_turn
  def command({:tool_request, key, request}), do: {:start_tool, key, request}
  def command({:cost, cost}), do: {:report_cost, cost}
  def command({:turn_ended, outcome}), do: {:end_turn, outcome}
  def command({:failed, :workbench_gone}), do: :replace
  def command({:failed, reason}), do: {:close, Blockers.from_failure(reason)}
end
