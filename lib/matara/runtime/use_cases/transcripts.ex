defmodule Matara.Runtime.UseCases.Transcripts do
  @moduledoc false

  import Ecto.Query
  import Matara.Input, only: [parse_counter: 2, invalid_input: 2]

  alias Matara.Repo
  alias Matara.Runtime
  alias Matara.Runtime.TranscriptPart
  alias Matara.Work

  @cap 64 * 1024 * 1024
  @max_attempt 2_147_483_647
  @cut ~s({"kind":"cut","reason":"transcript over 64 MB"}\n)

  def read_transcript(scope, work_item_id, requested_attempt) do
    with {:ok, item} <- Work.fetch_work_item(work_item_id),
         :ok <- Bodyguard.permit(Runtime, :read_transcript, scope, item),
         do: read(item.id, requested_attempt)
  end

  defp read(work_item_id, requested_attempt) do
    with {:ok, attempt} <- read_attempt(requested_attempt) do
      parts =
        Repo.all(
          from part in TranscriptPart,
            where: part.work_item_id == ^work_item_id,
            order_by: part.seq,
            select: map(part, [:attempt, :jsonl, :size])
        )

      cut = if Enum.sum_by(parts, & &1.size) >= @cap, do: [@cut], else: []
      {:ok, body(parts, attempt) ++ cut}
    end
  end

  defp body(parts, nil) do
    parts
    |> Enum.group_by(& &1.attempt, & &1.jsonl)
    |> Enum.sort()
    |> Enum.map(fn {number, bytes} -> [~s({"kind":"attempt","attempt":#{number}}\n), bytes] end)
  end

  defp body(parts, attempt), do: for(%{attempt: ^attempt, jsonl: jsonl} <- parts, do: jsonl)

  defp read_attempt(nil), do: {:ok, nil}

  defp read_attempt(text) do
    case parse_counter(text, 1..@max_attempt) do
      {:ok, number} -> {:ok, number}
      _ -> invalid_input(:attempt, "must be a positive 32-bit integer")
    end
  end
end
