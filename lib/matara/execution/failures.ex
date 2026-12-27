defmodule Matara.Execution.Failures do
  @moduledoc "Why a session could not go on, as `{:failure, reason, detail}`."

  def workbench_failed(message),
    do: failure("workbench_failed", message || "The Workbench failed.")

  def not_ready(minutes),
    do: failure("workbench_failed", "The Workbench was not ready after #{minutes} minutes.")

  def create_refused(reason),
    do: failure("workbench_failed", "The Workbench could not be created: #{inspect(reason)}")

  def create_unanswered,
    do: failure("workbench_failed", "The Workbench Provider did not answer create.")

  def setup_failed(step, why), do: failure("setup_failed", "Setup failed at #{step}: #{why}")

  def setup_dropped(step, times),
    do: setup_failed(step, "its connection dropped #{times} times while preparing the Workbench")

  def extension_unregistered(identifier),
    do: setup_failed("Extension #{identifier}", "the session needs it, and it is not registered")

  def extension_disabled(identifier),
    do: setup_failed("Extension #{identifier}", "the session needs it, and it is disabled")

  def no_inference(why),
    do: failure("agent_start_failed", "The Extension gave the agent no model: #{why}")

  def agent_exited(code),
    do: failure("agent_exited", "The agent exited#{if code, do: " with code #{code}"}.")

  def from_failure(:mcp_unsupported),
    do:
      failure(
        "harness_unsupported",
        "The Harness cannot work with Matara: it does not take MCP servers over ACP."
      )

  def from_failure({:unsupported, message}), do: failure("harness_unsupported", message)

  def from_failure(:too_many_stops),
    do:
      failure(
        "agent_restarted_too_often",
        "The agent had to be stopped and started again three times within ten minutes."
      )

  def from_failure({:agent_exited, code}), do: agent_exited(code)

  def from_failure({:agent_start_failed, reason}),
    do: failure("agent_start_failed", "The agent could not be started: #{inspect(reason)}")

  def from_failure(reason),
    do: failure("agent_failed", "The agent session failed: #{inspect(reason)}")

  defp failure(reason, detail), do: {:failure, reason, detail}
end
