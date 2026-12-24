defmodule Matara.Execution.ExtensionRequests do
  @moduledoc "Answers what Extensions ask about Workbenches."
  @behaviour Matara.Extensions.RequestHandler

  alias Matara.Access.Scope
  alias Matara.Execution.Workbenches
  alias Matara.Ids
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Command
  alias Matara.WorkbenchProviders.ProviderError

  @default_timeout_ms 120_000
  @max_timeout_ms to_timeout(hour: 1)
  @answer_grace_ms to_timeout(minute: 1)

  @invalid_params {:error, -32_602, "Invalid params"}
  @unknown_workbench {:error, -32_004, "Unknown Workbench"}
  @timed_out {:error, -32_007, "Command timed out"}
  @unavailable {:error, -32_012, "Workbench unavailable"}
  @internal_error {:error, -32_603, "Internal error"}

  @impl true
  def handle_request(_identifier, "workbench/exec", params) do
    with {:ok, workbench_id, command} <- parse(params),
         {:ok, workbench} <- ready(workbench_id) do
      run(workbench, command)
    end
  end

  defp parse(%{"workbenchId" => workbench_id, "command" => command} = params)
       when is_binary(workbench_id) and is_list(command) do
    stdin = params["stdin"]
    env = params["env"] || %{}
    timeout_ms = params["timeoutMs"] || @default_timeout_ms

    if Enum.all?(command, &is_binary/1) and (is_nil(stdin) or is_binary(stdin)) and
         is_map(env) and Enum.all?(Map.values(env), &is_binary/1) and
         is_integer(timeout_ms) and timeout_ms in 1..@max_timeout_ms do
      {:ok, workbench_id,
       %Command{command: command, stdin: stdin, env: env, timeout_ms: timeout_ms}}
    else
      @invalid_params
    end
  end

  defp parse(_params), do: @invalid_params

  defp ready(workbench_id) do
    with {:ok, id} <- Ids.parse_workbench_id(workbench_id),
         {:ok, workbench} <- Workbenches.fetch(id) do
      if workbench.state == :ready, do: {:ok, workbench}, else: @unavailable
    else
      _none -> @unknown_workbench
    end
  end

  defp run(workbench, command) do
    case WorkbenchProviders.exec_workbench(
           Scope.system(),
           workbench.provider_id,
           to_string(workbench.id),
           command
         ) do
      {:ok, ref} -> await(ref, command.timeout_ms + @answer_grace_ms)
      {:error, :invalid_request} -> @invalid_params
      {:error, _not_connected} -> @unavailable
    end
  end

  defp await(ref, timeout) do
    receive do
      {^ref, reply} ->
        Process.demonitor(ref, [:flush])
        answer(reply)

      {:DOWN, ^ref, _, _, _} ->
        @unavailable
    after
      timeout ->
        Process.demonitor(ref, [:flush])
        @timed_out
    end
  end

  defp answer({:ok, result}),
    do:
      {:ok,
       %{
         exitCode: result.exit_code,
         stdout: result.stdout,
         stderr: result.stderr,
         truncated: result.truncated
       }}

  defp answer({:error, %ProviderError{code: -32_004}}), do: @unknown_workbench
  defp answer({:error, %ProviderError{code: -32_007}}), do: @timed_out

  defp answer({:error, %ProviderError{code: code, message: message}}) when is_binary(message),
    do: {:error, code, message}

  defp answer(_unusable), do: @internal_error
end
