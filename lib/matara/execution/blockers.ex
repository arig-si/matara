defmodule Matara.Execution.Blockers do
  @moduledoc "The reason and text of each Blocker an LLM Worker raises, as `{:blocker, reason, detail}`."

  def workbench_failed(message),
    do: blocker("workbench_failed", message || "The Workbench failed.")

  def not_ready(minutes),
    do: blocker("workbench_failed", "The Workbench was not ready after #{minutes} minutes.")

  def create_refused(reason),
    do: blocker("workbench_failed", "The Workbench could not be created: #{inspect(reason)}")

  def create_unanswered,
    do: blocker("workbench_failed", "The Workbench Provider did not answer create.")

  def setup_failed(step, why), do: blocker("setup_failed", "Setup failed at #{step}: #{why}")

  def setup_dropped(step, times),
    do: setup_failed(step, "its connection dropped #{times} times while preparing the Workbench")

  def extension_unregistered(identifier),
    do:
      setup_failed("Extension #{identifier}", "the Station declares it, and it is not registered")

  def extension_disabled(identifier),
    do: setup_failed("Extension #{identifier}", "the Station declares it, and it is disabled")

  def setup_unreadable,
    do:
      blocker(
        "setup_failed",
        "Setup failed at the Station's setup script: the Work Item's Station or Floor could not be read"
      )

  def no_inference(why),
    do: blocker("agent_start_failed", "The Extension gave the agent no model: #{why}")

  def agent_exited(code),
    do: blocker("agent_exited", "The agent exited#{if code, do: " with code #{code}"}.")

  def message_too_large,
    do: blocker("agent_failed", "A message to the agent was too large to send.")

  def gave_up(turns, cause),
    do: blocker("gave_up", "The agent failed #{turns} Turns in a row: #{inspect(cause)}")

  def from_failure(:mcp_unsupported),
    do:
      blocker(
        "harness_unsupported",
        "The Harness cannot work with Matara: it does not declare agentCapabilities.mcpCapabilities.acp."
      )

  def from_failure({:unsupported, message}), do: blocker("harness_unsupported", message)

  def from_failure(:too_many_stops),
    do:
      blocker(
        "agent_restarted_too_often",
        "The agent had to be stopped and started again three times within ten minutes."
      )

  def from_failure({:agent_exited, code}), do: agent_exited(code)

  def from_failure({:agent_start_failed, reason}),
    do: blocker("agent_start_failed", "The agent could not be started: #{inspect(reason)}")

  def from_failure(reason),
    do: blocker("agent_failed", "The agent session failed: #{inspect(reason)}")

  defp blocker(reason, detail), do: {:blocker, reason, detail}
end
