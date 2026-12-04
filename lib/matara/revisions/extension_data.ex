defmodule Matara.Revisions.ExtensionData do
  @moduledoc false
  use Ecto.Type

  alias Matara.Extensions.Extension

  def type, do: :map

  def cast(%{} = declarations) when not is_struct(declarations) do
    declarations
    |> Enum.sort()
    |> Enum.reduce_while({:ok, declarations}, fn {identifier, data}, result ->
      cond do
        not Extension.identifier?(identifier) ->
          {:halt, {:error, message: "must use valid Extension identifiers"}}

        not is_map(data) or not json_value?(data) ->
          {:halt,
           {:error,
            message: "data for %{identifier} must be a JSON object", identifier: identifier}}

        true ->
          {:cont, result}
      end
    end)
  end

  def cast(_value), do: {:error, message: "must be an object"}

  # Store each value as JSON text inside the map so escaped NULs in data survive JSONB.
  # Keeping the identifiers as keys lets the database page and compare references.
  def dump(data) when is_map(data),
    do: {:ok, Map.new(data, fn {identifier, value} -> {identifier, JSON.encode!(value)} end)}

  def load(data) when is_map(data),
    do: {:ok, Map.new(data, fn {identifier, value} -> {identifier, JSON.decode!(value)} end)}

  defp json_value?(value) when is_map(value) and not is_struct(value),
    do:
      Enum.all?(value, fn {key, child} ->
        is_binary(key) and String.valid?(key) and json_value?(child)
      end)

  defp json_value?(value) when is_list(value), do: Enum.all?(value, &json_value?/1)
  defp json_value?(value) when is_binary(value), do: String.valid?(value)
  defp json_value?(value), do: is_number(value) or is_boolean(value) or is_nil(value)
end
