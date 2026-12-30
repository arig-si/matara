defmodule MataraWeb.ExtensionAPI.FileHandler do
  @moduledoc false
  @behaviour MataraWeb.ExtensionAPI.RequestHandler

  alias Matara.Execution
  alias Matara.WorkbenchProviders.FileWrite
  alias MataraWeb.ExtensionAPI.Errors

  @impl true
  def methods, do: ~w(file/read file/write file/upload)

  @impl true
  def handle_request(_identifier, "file/write", params) do
    with {:ok, workbench_id, file_write} <- parse_file_write(params) do
      reply(Execution.write_file(workbench_id, file_write))
    end
  end

  def handle_request(_identifier, "file/read", %{"workbenchId" => id, "path" => path})
      when is_binary(id) and is_binary(path) and path != "",
      do: reply(Execution.read_file(id, path))

  def handle_request(_identifier, "file/upload", %{"workbenchId" => id}) when is_binary(id),
    do: reply(Execution.file_upload_links(id))

  def handle_request(_identifier, _method, _params), do: Errors.invalid_params()

  defp reply(:ok), do: {:ok, %{}}
  defp reply({:ok, bytes, url}), do: {:ok, %{bytes: bytes, url: url}}
  defp reply({:ok, links}), do: {:ok, links}

  defp reply({:error, :no_answer}),
    do: Errors.reply({:transfer_failed, "the Workbench Provider did not answer"})

  defp reply({:error, reason}), do: Errors.reply(reason)

  @default_timeout_ms 120_000
  @max_timeout_ms to_timeout(hour: 1)

  defp parse_file_write(%{"workbenchId" => workbench_id, "path" => path, "from" => from} = params)
       when is_binary(workbench_id) and is_binary(path) and path != "" and is_binary(from) do
    timeout_ms = params["timeoutMs"] || @default_timeout_ms

    if is_integer(timeout_ms) and timeout_ms in 1..@max_timeout_ms do
      {:ok, workbench_id, %FileWrite{path: path, from: from, timeout_ms: timeout_ms}}
    else
      Errors.invalid_params()
    end
  end

  defp parse_file_write(_params), do: Errors.invalid_params()
end
