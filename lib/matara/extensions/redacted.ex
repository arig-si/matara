defmodule Matara.Extensions.Redacted do
  @moduledoc "Something that may hold a secret an Extension stores. It prints without its contents."

  @enforce_keys [:reveal]
  defstruct [:reveal, :size]

  def wrap(nil), do: nil

  def wrap(value) when is_binary(value),
    do: %__MODULE__{reveal: fn -> value end, size: byte_size(value)}

  def wrap(value), do: %__MODULE__{reveal: fn -> value end}

  def reveal(%__MODULE__{reveal: reveal}), do: reveal.()
  def reveal(value), do: value

  defimpl Inspect do
    def inspect(%{size: nil}, _options), do: "#Redacted<>"
    def inspect(%{size: size}, _options), do: "#Redacted<#{size} bytes>"
  end
end
