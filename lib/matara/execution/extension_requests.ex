defmodule Matara.Execution.ExtensionRequests do
  @moduledoc "Answers what Extensions ask about Workbenches and Work Items."
  @behaviour Matara.Extensions.RequestHandler

  alias Matara.Access.Scope
  alias Matara.Execution.FileExchange
  alias Matara.Execution.Workbenches
  alias Matara.Ids
  alias Matara.Work
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.Command
  alias Matara.WorkbenchProviders.FileRead
  alias Matara.WorkbenchProviders.FileWrite
  alias Matara.WorkbenchProviders.ProviderError

  @default_timeout_ms 120_000
  @max_timeout_ms to_timeout(hour: 1)
  @answer_grace_ms to_timeout(minute: 1)

  @invalid_params {:error, -32_602, "Invalid params"}
  @unknown_workbench {:error, -32_004, "Unknown Workbench"}
  @unknown_work_item {:error, -32_014, "Unknown Work Item"}
  @timed_out {:error, -32_007, "Command timed out"}
  @no_answer {:error, -32_008, "Transfer failed", "the Workbench Provider did not answer"}
  @no_object_storage {:error, -32_008, "Transfer failed", "Matara has no object storage"}
  @unavailable {:error, -32_012, "Workbench unavailable"}
  @internal_error {:error, -32_603, "Internal error"}

  @impl true
  def handle_request(_identifier, "workbench/exec", params) do
    with {:ok, workbench_id, command} <- parse(params),
         {:ok, workbench} <- ready(workbench_id) do
      Scope.system()
      |> WorkbenchProviders.exec_workbench(
        workbench.provider_id,
        to_string(workbench.id),
        command
      )
      |> outcome(command.timeout_ms, @timed_out)
    end
  end

  def handle_request(_identifier, "file/write", params) do
    with {:ok, workbench_id, file_write} <- parse_file_write(params),
         {:ok, workbench} <- ready(workbench_id) do
      Scope.system()
      |> WorkbenchProviders.write_file(
        workbench.provider_id,
        to_string(workbench.id),
        file_write
      )
      |> outcome(file_write.timeout_ms, @no_answer)
    end
  end

  def handle_request(_identifier, "file/read", params) do
    with {:ok, workbench_id, path} <- parse_file_read(params),
         {:ok, workbench} <- ready(workbench_id),
         {:ok, %{to: to, from: from}} <- links(workbench),
         file_read = %FileRead{path: path, to: to, timeout_ms: @default_timeout_ms},
         {:ok, read} <-
           Scope.system()
           |> WorkbenchProviders.read_file(
             workbench.provider_id,
             to_string(workbench.id),
             file_read
           )
           |> outcome(file_read.timeout_ms, @no_answer) do
      {:ok, Map.put(read, :url, from)}
    end
  end

  def handle_request(_identifier, "file/upload", %{"workbenchId" => workbench_id})
      when is_binary(workbench_id) do
    with {:ok, workbench} <- ready(workbench_id), do: links(workbench)
  end

  def handle_request(_identifier, "file/upload", _params), do: @invalid_params

  def handle_request(_identifier, "workItem/get", %{"workItemId" => work_item_id})
      when is_binary(work_item_id) do
    with {:ok, id} <- Ids.parse_work_item_id(work_item_id),
         {:ok, item} <- Work.fetch_work_item(id) do
      {:ok, %{ended: Work.work_item_ended?(item)}}
    else
      _none -> @unknown_work_item
    end
  end

  def handle_request(_identifier, "workItem/get", _params), do: @invalid_params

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

  defp parse_file_write(%{"workbenchId" => workbench_id, "path" => path, "from" => from} = params)
       when is_binary(workbench_id) and is_binary(path) and path != "" and is_binary(from) do
    timeout_ms = params["timeoutMs"] || @default_timeout_ms

    if is_integer(timeout_ms) and timeout_ms in 1..@max_timeout_ms and fetchable?(from) do
      {:ok, workbench_id, %FileWrite{path: path, from: from, timeout_ms: timeout_ms}}
    else
      @invalid_params
    end
  end

  defp parse_file_write(_params), do: @invalid_params

  defp fetchable?(from) do
    case URI.new(from) do
      {:ok, %URI{scheme: "https", host: host}} when host not in [nil, ""] -> true
      {:ok, %URI{}} -> FileExchange.link?(from)
      {:error, _part} -> false
    end
  end

  defp parse_file_read(%{"workbenchId" => workbench_id, "path" => path})
       when is_binary(workbench_id) and is_binary(path) and path != "",
       do: {:ok, workbench_id, path}

  defp parse_file_read(_params), do: @invalid_params

  defp links(workbench) do
    with {:error, :no_object_storage} <- FileExchange.links(to_string(workbench.id)),
         do: @no_object_storage
  end

  defp ready(workbench_id) do
    with {:ok, id} <- Ids.parse_workbench_id(workbench_id),
         {:ok, workbench} <- Workbenches.fetch(id) do
      if workbench.state == :ready, do: {:ok, workbench}, else: @unavailable
    else
      _none -> @unknown_workbench
    end
  end

  defp outcome({:ok, ref}, timeout_ms, no_answer) do
    receive do
      {^ref, reply} ->
        Process.demonitor(ref, [:flush])
        answer(reply)

      {:DOWN, ^ref, _, _, _} ->
        @unavailable
    after
      timeout_ms + @answer_grace_ms ->
        Process.demonitor(ref, [:flush])
        no_answer
    end
  end

  defp outcome({:error, :invalid_request}, _timeout_ms, _no_answer), do: @invalid_params
  defp outcome({:error, _not_connected}, _timeout_ms, _no_answer), do: @unavailable

  defp answer(:ok), do: {:ok, %{}}
  defp answer({:ok, bytes}) when is_integer(bytes), do: {:ok, %{bytes: bytes}}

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

  defp answer({:error, %ProviderError{code: -32_008, data: reason}}),
    do: {:error, -32_008, "Transfer failed", reason}

  defp answer({:error, %ProviderError{code: code, message: message}}) when is_binary(message),
    do: {:error, code, message}

  defp answer(_unusable), do: @internal_error
end
