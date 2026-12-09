defmodule Matara.Work.UseCases.Transcripts do
  @moduledoc """
  Keeps the transcripts of Work Items in `work_item_transcript_parts`, one row
  per appended part. It appends no event and takes no lock.

  The supplier of a Work Item appends to its transcript. Every person reads
  it, and no runner or runtime does.

  A part that names a `file` and a `from` is stored once: appending it again
  returns the receipt of the stored part.

  A transcript holds 64 MB across the attempts of its Work Item. The part that
  reaches the limit is kept whole, and parts appended later are not stored.
  Once the stored parts have reached the limit, every read, of one attempt or
  of all, ends with the cut line. Nothing keeps a running total: appends at the
  same instant may store parts past the limit, and a read returns those too.
  """

  import Ecto.Query
  import Matara.Input, only: [parse_input: 3, parse_counter: 2, invalid_input: 2]

  alias Matara.Repo
  alias Matara.Access.Scope
  alias Matara.Work.{Queries, TranscriptPart, UseCases}

  @cap 64 * 1024 * 1024
  @max_part 1024 * 1024
  @max_turn 2_147_483_647
  @cut ~s({"kind":"cut","reason":"transcript over 64 MB"}\n)
  @receipt ~w(id seq work_item_id attempt turn size created_at)a

  def append_transcript(scope, work_item_id, attrs) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, :append_transcript, item),
         do: append(item, scope.station_id, attrs)
  end

  def read_transcript(scope, work_item_id, requested_attempt) do
    with {:ok, item} <- Queries.WorkItems.find_item(work_item_id),
         :ok <- authorize(scope, :read_transcript, item),
         do: read(item.id, requested_attempt)
  end

  defp append(item, station_id, attrs) do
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

  defp authorize(%Scope{kind: :person}, :read_transcript, _item), do: :ok

  defp authorize(_scope, :read_transcript, item),
    do: {:error, {:forbidden, "Only a person can read the transcript of Work Item #{item.id}."}}

  defp authorize(scope, :append_transcript, item) do
    if UseCases.WorkItems.supplier?(item, scope),
      do: :ok,
      else:
        {:error,
         {:forbidden,
          "Only the supplier of Work Item #{item.id} can append to the transcript of it."}}
  end
end
