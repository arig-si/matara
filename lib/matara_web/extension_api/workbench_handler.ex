defmodule MataraWeb.ExtensionAPI.WorkbenchHandler do
  @moduledoc false
  @behaviour MataraWeb.ExtensionAPI.RequestHandler

  alias Matara.Execution
  alias Matara.WorkbenchProviders.Command
  alias MataraWeb.ExtensionAPI.Errors

  @impl true
  def methods, do: ~w(workbench/exec)

  @impl true
  def handle_request(_identifier, "workbench/exec", params) do
    with {:ok, workbench_id, command} <- parse(params),
         {:ok, result} <- Execution.exec_workbench(workbench_id, command) do
      {:ok,
       %{
         exitCode: result.exit_code,
         stdout: result.stdout,
         stderr: result.stderr,
         truncated: result.truncated
       }}
    else
      {:error, :no_answer} -> Errors.reply(:command_timed_out)
      {:error, reason} -> Errors.reply(reason)
    end
  end

  @default_timeout_ms 120_000
  @max_timeout_ms to_timeout(hour: 1)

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
      {:error, :invalid_request}
    end
  end

  defp parse(_params), do: {:error, :invalid_request}
end
