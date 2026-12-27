defmodule ACP2.OpenEnum do
  @moduledoc false
  use Ecto.ParameterizedType

  def init(opts), do: Map.new(opts[:values], &{Atom.to_string(&1), &1})

  def type(_known), do: :string

  def cast(value, known) when is_binary(value), do: {:ok, Map.get(known, value, value)}
  def cast(nil, _known), do: {:ok, nil}
  def cast(_value, _known), do: :error

  def load(value, _loader, known), do: cast(value, known)

  def dump(nil, _dumper, _known), do: {:ok, nil}
  def dump(value, _dumper, _known), do: {:ok, to_string(value)}
end
