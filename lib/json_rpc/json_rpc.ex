defmodule JSONRPC do
  @moduledoc "JSON-RPC 2.0 messages."

  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result

  @version "2.0"

  defguardp is_id(id) when is_integer(id) or is_binary(id)

  def decode(text) do
    case JSON.decode(text) do
      {:ok, decoded} -> {:ok, decoded}
      {:error, _} -> {:error, Error.new(nil, :parse_error)}
    end
  end

  def parse(%{"jsonrpc" => @version, "method" => method} = message)
      when is_binary(method) and not is_map_key(message, "result") and
             not is_map_key(message, "error") do
    case {Map.fetch(message, "id"), read_params(message)} do
      {:error, {:ok, params}} ->
        {:ok, %Notification{method: method, params: params}}

      {{:ok, id}, {:ok, params}} when is_id(id) ->
        {:ok, %Request{id: id, method: method, params: params}}

      _ ->
        invalid_request(message)
    end
  end

  def parse(%{"method" => _} = message), do: invalid_request(message)

  def parse(%{"jsonrpc" => @version, "id" => id, "result" => result} = message)
      when is_id(id) and not is_map_key(message, "error"),
      do: {:ok, %Result{id: id, result: result}}

  def parse(%{"jsonrpc" => @version, "id" => id, "error" => %{"code" => code} = error} = message)
      when (is_id(id) or is_nil(id)) and is_integer(code) and not is_map_key(message, "result") do
    {:ok, %Error{id: id, code: code, message: error["message"], data: error["data"]}}
  end

  def parse(message) when is_map_key(message, "result") or is_map_key(message, "error"),
    do: {:error, :invalid_response}

  def parse(message), do: invalid_request(message)

  def encode(message), do: message |> to_map() |> Map.put(:jsonrpc, @version) |> JSON.encode!()

  defp read_params(%{"params" => params}) when is_map(params) or is_list(params),
    do: {:ok, params}

  defp read_params(%{"params" => nil}), do: {:ok, %{}}
  defp read_params(%{"params" => _}), do: :error
  defp read_params(_), do: {:ok, %{}}

  defp invalid_request(%{"id" => id}) when is_id(id),
    do: {:error, Error.new(id, :invalid_request)}

  defp invalid_request(_), do: {:error, Error.new(nil, :invalid_request)}

  defp to_map(%Request{id: id, method: method, params: params}),
    do: %{id: id, method: method, params: params}

  defp to_map(%Notification{method: method, params: params}),
    do: %{method: method, params: params}

  defp to_map(%Result{id: id, result: result}), do: %{id: id, result: result}

  defp to_map(%Error{id: id, code: code, message: message, data: nil}),
    do: %{id: id, error: %{code: code, message: message}}

  defp to_map(%Error{id: id, code: code, message: message, data: data}),
    do: %{id: id, error: %{code: code, message: message, data: data}}
end
