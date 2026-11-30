defmodule Matara.Work.TranscriptPart do
  @moduledoc false
  use Matara.Schema

  schema "work_transcript_parts" do
    field :seq, :integer, read_after_writes: true
    field :work_item_id, :binary_id
    field :station_id, :binary_id
    field :attempt, :integer
    field :turn, :integer
    field :jsonl, :binary
    field :size, :integer
    field :file, Ecto.UUID
    field :from, :integer
    field :created_at, :utc_datetime_usec
  end
end
