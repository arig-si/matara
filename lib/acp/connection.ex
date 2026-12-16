defmodule ACP.Connection do
  @moduledoc "An ACP connection over stdio or a caller-supplied stream."

  @max_frame_bytes 1_048_576

  def with_transport({:stream, connect}, opts, fun) do
    {transport_id, write} = connect.()

    fun.(%{
      transport_id: transport_id,
      exit_source: Keyword.get(opts, :exit_source, transport_id),
      write: write
    })
  end

  def with_transport({:local, executable, args}, opts, fun) do
    remove = Map.keys(System.get_env()) -- ~w(PATH LANG LC_ALL TMPDIR)

    port =
      Port.open({:spawn_executable, executable}, [
        :binary,
        :use_stdio,
        :exit_status,
        :hide,
        {:args, args},
        {:env, Enum.map(remove, &{String.to_charlist(&1), false})},
        {:line, @max_frame_bytes}
      ])

    try do
      fun.(%{
        transport_id: port,
        exit_source: Keyword.get(opts, :exit_source, port),
        write: &send_line(port, &1)
      })
    after
      close(port)
    end
  end

  defp close(port) do
    Port.close(port)
  rescue
    ArgumentError -> :ok
  end

  defp send_line(port, line) do
    Port.command(port, [line, "\n"])
  rescue
    ArgumentError -> {:error, :disconnected}
  end

  def write(connection, message) do
    line = JSON.encode!(message)

    if byte_size(line) > @max_frame_bytes do
      {:error, :too_large}
    else
      case connection.write.(line) do
        {:error, _} = error -> error
        _ -> :ok
      end
    end
  end

  def read(%{transport_id: transport_id, exit_source: exit_source}, timeout) do
    receive do
      :interrupt_acp ->
        :interrupted

      {exit, {:exit_status, code}} when exit in [transport_id, exit_source] ->
        {:error, {:exit, code}}

      {^transport_id, {:data, {:eol, line}}} when byte_size(line) <= @max_frame_bytes ->
        decode_message(line)

      {^transport_id, {:data, {kind, _}}} when kind in [:noeol, :eol] ->
        {:error, :too_large}
    after
      timeout -> {:error, :timeout}
    end
  end

  def await_interrupt(%{transport_id: transport_id, exit_source: exit_source}, timeout) do
    receive do
      :interrupt_acp ->
        :interrupted

      {exit, {:exit_status, code}} when exit in [transport_id, exit_source] ->
        {:error, {:exit, code}}
    after
      timeout -> :timeout
    end
  end

  defp decode_message(line) do
    case JSON.decode(line) do
      {:ok, %{"jsonrpc" => "2.0"} = message} -> classify_message(message)
      _ -> {:error, :invalid_response}
    end
  end

  defp classify_message(%{"method" => method} = message)
       when is_binary(method) and not is_map_key(message, "result") and
              not is_map_key(message, "error") do
    params = Map.get(message, "params", %{})

    case Map.fetch(message, "id") do
      {:ok, request_id} when is_integer(request_id) or is_binary(request_id) ->
        {:request, method, params, request_id}

      :error ->
        {:notification, method, params}

      _ ->
        {:error, :invalid_response}
    end
  end

  defp classify_message(%{"id" => request_id, "result" => result} = message)
       when not is_map_key(message, "error") and not is_map_key(message, "method"),
       do: {:result, result, request_id}

  defp classify_message(
         %{"id" => request_id, "error" => %{"code" => error_code} = error} = message
       )
       when is_integer(error_code) and not is_map_key(message, "result") and
              not is_map_key(message, "method"), do: {:error, error, request_id}

  defp classify_message(_), do: {:error, :invalid_response}
end
