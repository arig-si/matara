defmodule Matara.Execution.ProviderErrorsTest do
  use ExUnit.Case, async: true

  alias Matara.Execution.ProviderErrors
  alias Matara.WorkbenchProviders.ProviderError

  defp error(code), do: %ProviderError{code: code, message: "m"}

  test "tells a connection problem from an answer" do
    assert :connection = ProviderErrors.classify(:not_connected)
    assert :connection = ProviderErrors.classify(:timeout)
    assert :unknown_agent = ProviderErrors.classify(error(-32_005))
    assert :gone = ProviderErrors.classify(error(-32_006))
    assert :gone = ProviderErrors.classify(error(-32_602))
    assert {:fatal, :workbench_gone} = ProviderErrors.classify(error(-32_004))

    assert {:fatal, {:harness_start_failed, %ProviderError{code: -32_003}}} =
             ProviderErrors.classify(error(-32_003))

    assert :refused = ProviderErrors.classify(error(-32_603))
    assert :refused = ProviderErrors.classify(:invalid_request)
  end

  test "retries a refusal twice and gives up the third time" do
    assert :retry = ProviderErrors.refusal(0)
    assert :retry = ProviderErrors.refusal(1)
    assert :give_up = ProviderErrors.refusal(2)
  end
end
