defmodule Matara.Execution.ProviderErrorsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.ProviderErrors
  alias Matara.WorkbenchProviders.ProviderError

  defp error(reason), do: %ProviderError{reason: reason, code: 1, message: "m"}

  test "tells a connection problem from an answer" do
    assert :connection = ProviderErrors.classify(:not_connected)
    assert :connection = ProviderErrors.classify(:timeout)
    assert :unknown_agent = ProviderErrors.classify(error(:unknown_agent))
    assert :gone = ProviderErrors.classify(error(:messages_gone))
    assert :gone = ProviderErrors.classify(error(:invalid_request))
    assert {:fatal, :workbench_gone} = ProviderErrors.classify(error(:unknown_workbench))

    assert {:fatal, {:agent_start_failed, %ProviderError{reason: :unsupported_harness}}} =
             ProviderErrors.classify(error(:unsupported_harness))

    assert :refused = ProviderErrors.classify(error(:other))
    assert :refused = ProviderErrors.classify(:invalid_request)
  end

  test "retries a refusal twice and gives up the third time" do
    assert :retry = ProviderErrors.refusal(0)
    assert :retry = ProviderErrors.refusal(1)
    assert :give_up = ProviderErrors.refusal(2)
  end
end
