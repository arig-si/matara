defmodule ACP.Connection do
  @moduledoc "A line stream backed by a local port or a caller-supplied transport."

  @max_frame_bytes 1_048_576

  def with_transport({:stream, connect}, opts, fun) do
    {id, write} = connect.()
    fun.(%{id: id, exit_source: Keyword.get(opts, :exit_source, id), write: write})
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
        id: port,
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

  def read(%{id: id, exit_source: source}, timeout) do
    receive do
      :interrupt_acp ->
        :interrupted

      {exit, {:exit_status, code}} when exit in [id, source] ->
        {:error, {:exit, code}}

      {^id, {:data, {:eol, line}}} when byte_size(line) <= @max_frame_bytes ->
        decode(line)

      {^id, {:data, {kind, _}}} when kind in [:noeol, :eol] ->
        {:error, :too_large}
    after
      timeout -> {:error, :timeout}
    end
  end

  def await_interrupt(%{id: id, exit_source: source}, timeout) do
    receive do
      :interrupt_acp -> :interrupted
      {exit, {:exit_status, code}} when exit in [id, source] -> {:error, {:exit, code}}
    after
      timeout -> :timeout
    end
  end

  defp decode(line) do
    case JSON.decode(line) do
      {:ok, %{"jsonrpc" => "2.0"} = message} -> frame(message)
      _ -> {:error, :invalid_response}
    end
  end

  defp frame(%{"method" => method} = message)
       when is_binary(method) and not is_map_key(message, "result") and
              not is_map_key(message, "error") do
    params = Map.get(message, "params", %{})

    case Map.fetch(message, "id") do
      {:ok, id} when is_integer(id) or is_binary(id) -> {:request, method, params, id}
      :error -> {:notification, method, params}
      _ -> {:error, :invalid_response}
    end
  end

  defp frame(%{"id" => id, "result" => result} = message)
       when not is_map_key(message, "error") and not is_map_key(message, "method"),
       do: {:result, result, id}

  defp frame(%{"id" => id, "error" => %{"code" => code} = error} = message)
       when is_integer(code) and not is_map_key(message, "result") and
              not is_map_key(message, "method"), do: {:error, error, id}

  defp frame(_), do: {:error, :invalid_response}
end
