defmodule Matara.Execution.WorkbenchOperations do
  @moduledoc false

  alias Matara.Access.Scope
  alias Matara.Execution.FileExchange
  alias Matara.Execution.Workbenches
  alias Matara.Ids
  alias Matara.WorkbenchProviders
  alias Matara.WorkbenchProviders.FileRead
  alias Matara.WorkbenchProviders.ProviderError

  @default_timeout_ms 120_000
  @answer_grace_ms to_timeout(minute: 1)

  def exec_workbench(workbench_id, command) do
    with {:ok, workbench} <- ready(workbench_id) do
      Scope.system()
      |> WorkbenchProviders.exec_workbench(
        workbench.provider_id,
        to_string(workbench.id),
        command
      )
      |> outcome(command.timeout_ms)
    end
  end

  def write_file(workbench_id, file_write) do
    with :ok <- validate_source(file_write.from),
         {:ok, workbench} <- ready(workbench_id) do
      Scope.system()
      |> WorkbenchProviders.write_file(
        workbench.provider_id,
        to_string(workbench.id),
        file_write
      )
      |> outcome(file_write.timeout_ms)
    end
  end

  def read_file(workbench_id, path) do
    with {:ok, workbench} <- ready(workbench_id),
         {:ok, %{to: to, from: from}} <- FileExchange.links(to_string(workbench.id)),
         file_read = %FileRead{path: path, to: to, timeout_ms: @default_timeout_ms},
         {:ok, bytes} <-
           Scope.system()
           |> WorkbenchProviders.read_file(
             workbench.provider_id,
             to_string(workbench.id),
             file_read
           )
           |> outcome(file_read.timeout_ms) do
      {:ok, bytes, from}
    end
  end

  def file_upload_links(workbench_id) do
    with {:ok, workbench} <- ready(workbench_id), do: FileExchange.links(to_string(workbench.id))
  end

  defp validate_source(from) do
    case URI.new(from) do
      {:ok, %URI{scheme: "https", host: host}} when host not in [nil, ""] -> :ok
      {:ok, %URI{}} -> if FileExchange.link?(from), do: :ok, else: {:error, :invalid_request}
      {:error, _part} -> {:error, :invalid_request}
    end
  end

  defp ready(workbench_id) do
    with {:ok, id} <- Ids.parse_workbench_id(workbench_id),
         {:ok, workbench} <- Workbenches.fetch(id) do
      if workbench.state == :ready, do: {:ok, workbench}, else: {:error, :unavailable}
    else
      _none -> {:error, :unknown_workbench}
    end
  end

  defp outcome({:ok, ref}, timeout_ms) do
    case WorkbenchProviders.await(ref, timeout_ms + @answer_grace_ms) do
      {:error, :not_connected} ->
        {:error, :unavailable}

      {:error, %ProviderError{reason: :transfer_failed, data: reason}} ->
        {:error, {:transfer_failed, reason}}

      {:error, %ProviderError{reason: reason}} ->
        {:error, reason}

      reply ->
        reply
    end
  end

  defp outcome({:error, :invalid_request}, _timeout_ms), do: {:error, :invalid_request}
  defp outcome({:error, _not_connected}, _timeout_ms), do: {:error, :unavailable}
end
