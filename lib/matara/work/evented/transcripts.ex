defmodule Matara.Work.Evented.Transcripts do
  @moduledoc """
  Keeps the transcripts of Work Items in `work_item_transcript_parts`, one row
  per appended part. It holds the same rules as
  `Matara.Work.UseCases.Transcripts`. It appends no event and takes no lock.

  A part that names a `file` and a `from` is stored once: appending it again
  returns the receipt of the stored part.

  A transcript holds 64 MB across the attempts of its Work Item. The part that
  reaches the limit is kept whole, and a read puts the cut line right after it.
  Parts appended later are not stored. Nothing keeps a running total: an append
  sums the stored parts, and a read finds the cut from their order. Appends at
  the same instant may therefore store parts past the limit, each answered with
  an ordinary receipt, and a read leaves them out.
  """

  import Ecto.Query
  import Matara.Input, only: [parse_input: 3, parse_counter: 2, invalid_input: 2]

  alias Matara.Repo
  alias Matara.Work.Evented.TranscriptPart

  @cap 64 * 1024 * 1024
  @max_part 1024 * 1024
  @max_turn 2_147_483_647
  @cut ~s({"kind":"cut","reason":"transcript over 64 MB"}\n)
  @receipt ~w(id seq work_item_id attempt turn size created_at)a

  def append(item, station_id, attrs) do
    with {:ok, fields} <- parse_input(attrs, [turn: 0..@max_turn, from: :integer], [:from]),
         {:ok, jsonl} <- part_bytes(attrs["jsonl"]),
         {:ok, file} <- dedupe_key(attrs["file"], fields[:from]) do
      part = %{
        work_item_id: item.id,
        station_id: station_id,
        attempt: attempt(attrs["attempt"], item.attempt),
        turn: fields.turn,
        jsonl: jsonl,
        size: byte_size(jsonl),
        file: file,
        from: fields[:from],
        created_at: DateTime.utc_now()
      }

      case duplicate(part) do
        nil -> store(part)
        receipt -> {:ok, receipt}
      end
    end
  end

  def read(work_item_id, requested_attempt) do
    with {:ok, attempt} <- read_attempt(requested_attempt) do
      parts = kept_by_attempt(work_item_id)

      if attempt do
        {:ok,
         parts |> where([part], part.attempt == ^attempt) |> Repo.all() |> Enum.map(&elem(&1, 1))}
      else
        body =
          Enum.map(Repo.all(parts), fn {number, bytes} ->
            [~s({"kind":"attempt","attempt":#{number}}\n), bytes]
          end)

        {:ok, body}
      end
    end
  end

  defp kept_by_attempt(work_item_id) do
    totalled =
      from part in TranscriptPart,
        where: part.work_item_id == ^work_item_id,
        windows: [so_far: [order_by: part.seq]],
        select: %{
          attempt: part.attempt,
          seq: part.seq,
          jsonl: part.jsonl,
          size: part.size,
          total: over(sum(part.size), :so_far)
        }

    from part in subquery(totalled),
      where: part.total - part.size < ^@cap,
      group_by: part.attempt,
      order_by: part.attempt,
      select:
        {part.attempt,
         fragment(
           "string_agg(CASE WHEN ? >= ? THEN ? || ? ELSE ? END, ''::bytea ORDER BY ?)",
           part.total,
           ^@cap,
           part.jsonl,
           type(^@cut, :binary),
           part.jsonl,
           part.seq
         )}
  end

  defp read_attempt(nil), do: {:ok, nil}

  defp read_attempt(text) do
    case parse_counter(text, 1..@max_turn) do
      {:ok, number} -> {:ok, number}
      _ -> invalid_input(:attempt, "must be a positive 32-bit integer")
    end
  end

  defp attempt(value, current) when is_integer(value) and value >= 1 and value <= current,
    do: value

  defp attempt(_value, current), do: current

  defp part_bytes(bytes) when is_binary(bytes) and byte_size(bytes) in 1..@max_part,
    do: {:ok, bytes}

  defp part_bytes(_value), do: invalid_input(:jsonl, "must be a string of 1 to 1048576 bytes")

  defp dedupe_key(nil, nil), do: {:ok, nil}
  defp dedupe_key(_file, nil), do: invalid_input(:from, "is required with file")

  defp dedupe_key(file, _offset) when is_binary(file) and byte_size(file) == 36 do
    case Ecto.UUID.cast(file) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> invalid_input(:file, "must be a UUID")
    end
  end

  defp dedupe_key(_file, _offset), do: invalid_input(:file, "must be a UUID")

  defp duplicate(%{file: nil}), do: nil

  defp duplicate(part) do
    Repo.one(
      from stored in TranscriptPart,
        where:
          stored.work_item_id == ^part.work_item_id and stored.file == ^part.file and
            stored.from == ^part.from,
        select: map(stored, ^@receipt)
    )
  end

  defp store(part) do
    if full?(part.work_item_id), do: {:ok, dropped(part)}, else: insert(part)
  end

  defp full?(work_item_id) do
    Repo.one(
      from part in TranscriptPart,
        where: part.work_item_id == ^work_item_id,
        select: coalesce(sum(part.size), 0) >= ^@cap
    )
  end

  defp dropped(part),
    do: part |> Map.merge(%{id: nil, seq: 0, size: 0}) |> Map.take(@receipt)

  defp insert(part) do
    case Repo.insert_all(TranscriptPart, [part], on_conflict: :nothing, returning: @receipt) do
      {1, [stored]} -> {:ok, Map.take(stored, @receipt)}
      {0, []} -> {:ok, duplicate(part)}
    end
  end
end
