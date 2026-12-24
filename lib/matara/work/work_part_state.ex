defmodule Matara.Work.WorkPartState do
  @moduledoc false

  @open [:planned, :started]

  def values, do: @open ++ [:done, :cancelled]

  def value_strings, do: Enum.map(values(), &Atom.to_string/1)

  def open?(%{state: state}), do: state in @open
end
