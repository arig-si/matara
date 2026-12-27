defmodule ACP2.FieldNames do
  @moduledoc false
  alias JSONRPC.Error
  alias JSONRPC.Notification
  alias JSONRPC.Request
  alias JSONRPC.Result

  @not_acp ["data", "params"]

  def from_acp(%Request{params: params} = message), do: %{message | params: underscore(params)}

  def from_acp(%Notification{params: params} = message),
    do: %{message | params: underscore(params)}

  def from_acp(%Result{result: result} = message), do: %{message | result: underscore(result)}
  def from_acp(%Error{} = message), do: message

  def to_acp(struct) when is_struct(struct) do
    for {field, value} <- Map.from_struct(struct), value != nil, into: %{} do
      {camelize(field), to_acp(value)}
    end
  end

  def to_acp(list) when is_list(list), do: Enum.map(list, &to_acp/1)
  def to_acp(value), do: value

  defp underscore(map) when is_map(map) do
    for {key, value} <- map, value != nil, into: %{} do
      {Macro.underscore(key), if(key in @not_acp, do: value, else: underscore(value))}
    end
  end

  defp underscore(list) when is_list(list), do: Enum.map(list, &underscore/1)
  defp underscore(value), do: value

  defp camelize(field) do
    [first | rest] = field |> Atom.to_string() |> String.split("_")
    Enum.join([first | Enum.map(rest, &String.capitalize/1)])
  end
end
