defmodule Matara.Execution.ProviderErrors do
  @moduledoc "What an error from a Workbench Provider means for the ACP link."

  alias Matara.WorkbenchProviders.ProviderError

  @max_attempts 3

  def classify(reason) when reason in [:not_connected, :timeout], do: :connection
  def classify(%ProviderError{reason: :unknown_agent}), do: :unknown_agent

  def classify(%ProviderError{reason: reason}) when reason in [:messages_gone, :invalid_request],
    do: :gone

  def classify(%ProviderError{reason: :unsupported_harness} = error),
    do: {:fatal, {:agent_start_failed, error}}

  def classify(%ProviderError{reason: :unknown_workbench}), do: {:fatal, :workbench_gone}
  def classify(_other), do: :refused

  def refusal(attempts) when attempts + 1 >= @max_attempts, do: :give_up
  def refusal(_attempts), do: :retry
end
