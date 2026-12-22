defmodule Matara.Execution.AgentEffects do
  @moduledoc "What each effect of an ACP step asks an LLM Worker to do."

  alias Matara.Execution.Blockers

  def command({:ready, _ready}), do: :agent_ready
  def command({:tool_request, key, params}), do: {:start_tool, key, params}
  def command({:cost, cost}), do: {:report_cost, cost}
  def command({:turn_ended, outcome}), do: {:end_turn, outcome}
  def command({:failed, :workbench_gone}), do: :replace
  def command({:failed, reason}), do: {:close, Blockers.from_failure(reason)}
end
