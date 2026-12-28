defmodule Matara.Execution.ProviderErrors do
  @moduledoc "What an error from a Workbench Provider means for the ACP link."

  alias Matara.WorkbenchProviders.ProviderError

  @max_attempts 3

  def classify(reason) when reason in [:not_connected, :timeout], do: :connection
  def classify(%ProviderError{code: -32_005}), do: :unknown_agent
  def classify(%ProviderError{code: code}) when code in [-32_006, -32_602], do: :gone

  def classify(%ProviderError{code: -32_003} = error),
    do: {:fatal, {:harness_start_failed, error}}

  def classify(%ProviderError{code: -32_004}), do: {:fatal, :workbench_gone}
  def classify(_other), do: :refused

  def refusal(attempts) when attempts + 1 >= @max_attempts, do: :give_up
  def refusal(_attempts), do: :retry
end
