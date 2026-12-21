defmodule Matara.Execution.MessageNumbers do
  @moduledoc "Numbers the messages of one direction of an ACP link, from 1."

  def number(link, lines) do
    first = link.sent + 1
    numbered = lines |> Enum.with_index(first) |> Enum.map(fn {line, seq} -> {seq, line} end)
    {%{link | sent: link.sent + length(lines)}, numbered}
  end

  def accept(%{received: received}, seq) when seq <= received, do: :duplicate
  def accept(%{received: received}, seq) when seq == received + 1, do: :next
  def accept(%{received: _received}, _seq), do: :gap
end
