defmodule Matara.Execution.ProviderReplies do
  @moduledoc "What each reply of a Workbench Provider or an Extension, or its silence, means for a session in each state, as a decision for its SessionServer to apply."

  alias Matara.Execution.Failures
  alias Matara.Execution.ProviderErrors
  alias Matara.WorkbenchProviders.ProviderError

  @max_silences 3
  @stderr_lines 20
  @stderr_chars 1_800

  @type changes :: keyword()
  @type decision ::
          {:next, atom(), changes()}
          | {:retry, changes()}
          | {:ask_again, changes()}
          | {:start_agent, struct()}
          | :step_done
          | :start_over
          | {:retry_destroy, term()}
          | {:close, {:failure, String.t(), String.t()}}
          | {:restart, :stop | :no_stop}
          | :begin_handshake
          | {:rejoin, non_neg_integer()}
          | :stopped
          | :destroyed
          | :replace
          | :ignore

  def reply(:creating, :create, :ok, %{relist?: true}), do: {:next, :listing, relist?: false}
  def reply(:creating, :create, :ok, _ctx), do: {:next, :awaiting_ready, []}

  def reply(:creating, :create, {:error, reason}, _ctx) do
    case ProviderErrors.classify(reason) do
      :connection -> {:retry, relist?: true}
      _answer -> {:close, Failures.create_refused(reason)}
    end
  end

  def reply(:listing, :list, {:ok, listed}, %{workbench_id: workbench_id}),
    do: listed(Enum.find(listed, &(&1.id == workbench_id)))

  def reply(:listing, :list, {:error, reason}, ctx), do: problem(reason, ctx)

  def reply(:setting_up, :setup, {:ok, %{exit_code: 0}}, _ctx), do: :step_done

  def reply(:setting_up, :setup, {:ok, %{exit_code: code, stderr: stderr}}, %{step: step}),
    do: {:close, Failures.setup_failed(step, exit_reason(code, stderr))}

  def reply(:setting_up, :setup, {:error, reason}, %{step: step}) do
    case ProviderErrors.classify(reason) do
      :connection -> :start_over
      {:fatal, :workbench_gone} -> :replace
      _failure -> {:close, Failures.setup_failed(step, error_reason(reason))}
    end
  end

  def reply(:setting_up, :prepare, {:ok, _result}, _ctx), do: :step_done
  def reply(:setting_up, :prepare, {:error, :not_connected}, _ctx), do: :extension_dropped

  def reply(:setting_up, :prepare, {:error, reason}, %{step: step}),
    do: {:close, Failures.setup_failed(step, extension_reason(reason))}

  def reply(:starting_agent, :inference, {:ok, inference}, _ctx), do: {:start_agent, inference}
  def reply(:starting_agent, :inference, {:error, :not_connected}, _ctx), do: {:retry, []}

  def reply(:starting_agent, :inference, {:error, reason}, _ctx),
    do: {:close, Failures.no_inference(extension_reason(reason))}

  def reply(:starting_agent, :start_agent, :ok, _ctx),
    do: {:next, :attaching, mode: :fresh, attempts: 0}

  def reply(:starting_agent, :start_agent, {:error, reason}, ctx), do: problem(reason, ctx)

  def reply(:attaching, :attach, {:ok, 0}, %{mode: :fresh}), do: :begin_handshake
  def reply(:attaching, :attach, {:ok, _history}, %{mode: :fresh}), do: {:restart, :stop}
  def reply(:attaching, :attach, {:ok, theirs}, %{mode: :rejoin}), do: {:rejoin, theirs}

  def reply(:attaching, :attach, {:error, reason}, ctx) do
    case ProviderErrors.classify(reason) do
      :unknown_agent -> {:restart, :no_stop}
      :gone -> {:restart, :stop}
      _other -> problem(reason, ctx)
    end
  end

  def reply(:stopping, :stop_agent, :ok, _ctx), do: :stopped
  def reply(:stopping, :stop_agent, {:error, reason}, ctx), do: problem(reason, ctx)

  def reply(:closing, :destroy, :ok, _ctx), do: :destroyed

  def reply(:closing, :destroy, {:error, reason}, _ctx) do
    case ProviderErrors.classify(reason) do
      {:fatal, :workbench_gone} -> :destroyed
      _other -> {:retry_destroy, reason}
    end
  end

  def reply(_state, _kind, _reply, _ctx), do: :ignore

  def silence(:destroy, _ctx), do: {:retry, []}

  def silence(:prepare, %{step: step}),
    do: {:close, Failures.setup_failed(step, extension_reason(:timeout))}

  def silence(:setup, %{step: step}),
    do: {:close, Failures.setup_failed(step, "Command timed out")}

  def silence(:create, %{silences: silences}) when silences + 1 >= @max_silences,
    do: {:close, Failures.create_unanswered()}

  def silence(:create, %{silences: silences}), do: {:retry, silences: silences + 1, relist?: true}
  def silence(_kind, _ctx), do: {:ask_again, []}

  defp exit_reason(code, stderr) do
    case stderr |> without_nul() |> String.trim_trailing() do
      "" -> "the command exited with code #{code}"
      output -> last_lines(output)
    end
  end

  defp last_lines(output) do
    lines = output |> String.split("\n") |> Enum.take(-@stderr_lines) |> Enum.join("\n")
    String.slice(lines, max(String.length(lines) - @stderr_chars, 0), @stderr_chars)
  end

  defp error_reason(%ProviderError{message: message}) when is_binary(message),
    do: without_nul(message)

  defp error_reason(%ProviderError{code: code}),
    do: "the Workbench Provider answered with error #{code}"

  defp error_reason(:invalid_response), do: "the Workbench Provider's answer was not valid"

  defp error_reason(:invalid_request),
    do: "the command could not be sent to the Workbench Provider"

  defp extension_reason(:timeout), do: "no answer within 60 minutes"
  defp extension_reason(:unregistered), do: "it is not registered"
  defp extension_reason(:disabled), do: "it is disabled"
  defp extension_reason(:invalid_answer), do: "its answer was not valid"
  defp extension_reason(:too_large), do: "the request to the Extension is too large"

  defp extension_reason({:refused, _code, message}) when is_binary(message),
    do: without_nul(message)

  defp extension_reason({:refused, code, _message}),
    do: "the Extension answered with error #{code}"

  defp without_nul(text), do: String.replace(text, <<0>>, "")

  defp listed(nil), do: :replace
  defp listed(%{state: :ready}), do: {:next, :preparing, []}
  defp listed(%{state: :creating}), do: {:next, :awaiting_ready, []}

  defp listed(%{state: :failed, message: message}),
    do: {:close, Failures.workbench_failed(message)}

  defp problem(reason, ctx) do
    case ProviderErrors.classify(reason) do
      :connection -> {:retry, []}
      {:fatal, :workbench_gone} -> :replace
      {:fatal, failure} -> {:close, Failures.from_failure(failure)}
      _answer -> refused(reason, ctx)
    end
  end

  defp refused(reason, %{attempts: attempts}) do
    case ProviderErrors.refusal(attempts) do
      :give_up -> {:close, Failures.from_failure({:provider_refused, reason})}
      :retry -> {:retry, attempts: attempts + 1}
    end
  end
end
