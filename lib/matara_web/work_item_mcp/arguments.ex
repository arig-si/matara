defmodule MataraWeb.WorkItemMcp.Arguments do
  @moduledoc false

  def to_attrs(%{} = arguments) when not is_struct(arguments) do
    for {key, value} <- arguments,
        not is_nil(value),
        into: %{},
        do: {to_string(key), to_attrs(value)}
  end

  def to_attrs(values) when is_list(values), do: Enum.map(values, &to_attrs/1)
  def to_attrs(value), do: value
end
