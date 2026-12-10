defmodule Matara.Access.Principal do
  @moduledoc false
  use Ecto.Type

  defstruct [:kind, :id]

  def type, do: :string

  def cast(%__MODULE__{} = principal), do: {:ok, principal}
  def cast(_value), do: :error

  def load(value) when is_binary(value) do
    case String.split(value, ":", parts: 2) do
      [kind, id] -> {:ok, %__MODULE__{kind: kind, id: id}}
      _ -> :error
    end
  end

  def dump(%__MODULE__{kind: kind, id: id}), do: {:ok, "#{kind}:#{id}"}
  def dump(_value), do: :error
end
