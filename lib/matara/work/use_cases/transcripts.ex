defmodule Matara.Work.UseCases.Transcripts do
  import Ecto.Query
  import Matara.Input, only: [invalid_input: 2]
  import Matara.Work.Item, only: [is_supplier: 2]
  import Matara.Work.Queries.Items, only: [fetch_visible_item: 2]

  alias Matara.{Input, Repo}
  alias Matara.Access.Scope
  alias Matara.Work.{Transaction, TranscriptPart}

  @cap 64 * 1024 * 1024
  @max_part 1024 * 1024
  @max_turn 2_147_483_647
  @cut ~s({"kind":"cut","reason":"transcript over 64 MB"}\n)
  @receipt ~w(id seq work_item_id attempt turn size created_at)a

  def append_transcript(scope, item_id, attrs) do
    Repo.transact(fn ->
      with {:ok, item} <- fetch_visible_item(scope, item_id),
           :ok <- authorize(scope, :append_transcript, item),
           {:ok, _order} <- Transaction.lock(item.order_id),
           {:ok, item} <- fetch_visible_item(scope, item_id),
           {:ok, fields} <-
             Input.parse_input(attrs, [turn: 0..@max_turn, from: :integer], [:from]),
           {:ok, jsonl} <- part_bytes(attrs["jsonl"]),
           {:ok, file} <- dedupe_key(attrs["file"], fields[:from]) do
        part = %TranscriptPart{
          work_item_id: item.id,
          station_id: scope.station_id,
          attempt: attempt(attrs["attempt"], item.attempt),
          turn: fields.turn,
          jsonl: jsonl,
          size: byte_size(jsonl),
          file: file,
          from: fields[:from],
          created_at: DateTime.utc_now()
        }

        case duplicate(part) do
          nil -> store(item, part)
          receipt -> {:ok, receipt}
        end
      end
    end)
  end

  def read_transcript(scope, item_id, requested_attempt) do
    with {:ok, item} <- fetch_visible_item(scope, item_id),
         :ok <- authorize(scope, :read_transcript),
         {:ok, attempt} <- read_attempt(requested_attempt) do
      parts =
        from part in TranscriptPart,
          where: part.work_item_id == ^item.id,
          group_by: part.attempt,
          order_by: part.attempt,
          select:
            {part.attempt, fragment("string_agg(?, ''::bytea ORDER BY ?)", part.jsonl, part.seq)}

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

  defp read_attempt(nil), do: {:ok, nil}

  defp read_attempt(text) do
    case Input.parse_counter(text, 1..@max_turn) do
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
      from p in TranscriptPart,
        where:
          p.work_item_id == ^part.work_item_id and p.file == ^part.file and p.from == ^part.from,
        select: map(p, ^@receipt)
    )
  end

  defp store(%{transcript_bytes: bytes}, part) when bytes >= @cap,
    do: {:ok, Map.take(%{part | seq: 0, size: 0}, @receipt)}

  defp store(item, part) do
    total = item.transcript_bytes + part.size

    with {:ok, saved} <- Repo.insert(part),
         {:ok, bytes} <- store_cut(part, total),
         {:ok, _item} <- item |> Ecto.Changeset.change(transcript_bytes: bytes) |> Repo.update() do
      {:ok, Map.take(saved, @receipt)}
    end
  end

  defp store_cut(_part, total) when total < @cap, do: {:ok, total}

  defp store_cut(part, total) do
    cut = %{part | jsonl: @cut, size: byte_size(@cut), file: nil, from: nil}

    with {:ok, _cut} <- Repo.insert(cut), do: {:ok, total + byte_size(@cut)}
  end

  defp authorize(%Scope{kind: :person}, :read_transcript), do: :ok
  defp authorize(_scope, _action), do: {:error, :forbidden}

  defp authorize(scope, :append_transcript, item) when is_supplier(scope, item), do: :ok
  defp authorize(_scope, _action, _item), do: {:error, :forbidden}
end
