defmodule Matara.Execution.Numbering do
  @moduledoc "Numbers the messages of one direction of a conversation, from 1."

  def number(record, lines) do
    first = record.sent + 1
    numbered = lines |> Enum.with_index(first) |> Enum.map(fn {line, seq} -> {seq, line} end)
    {%{record | sent: record.sent + length(lines)}, numbered}
  end

  def accept(%{received: received}, seq) when seq <= received, do: :duplicate
  def accept(%{received: received}, seq) when seq == received + 1, do: :next
  def accept(%{received: _received}, _seq), do: :gap
end
