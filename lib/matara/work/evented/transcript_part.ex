defmodule Matara.Work.Evented.TranscriptPart do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key {:id, Ecto.UUID, autogenerate: false, read_after_writes: true}
  schema "work_item_transcript_parts" do
    field :seq, :integer, read_after_writes: true
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :station_id, Ecto.UUID
    field :attempt, :integer
    field :turn, :integer
    field :jsonl, :binary
    field :size, :integer
    field :file, Ecto.UUID
    field :from, :integer
    field :created_at, :utc_datetime_usec
  end
end
