defmodule Matara.Repo.Migrations.CreateWorkItemTranscriptParts do
  use Ecto.Migration

  def change do
    create table(:work_item_transcript_parts, primary_key: false) do
      add :id, :uuid, primary_key: true, default: fragment("uuidv7()")
      add :seq, :bigserial, null: false
      add :work_item_id, :uuid, null: false
      add :station_id, :uuid, null: false
      add :attempt, :integer, null: false
      add :turn, :integer, null: false
      add :jsonl, :binary, null: false
      add :size, :integer, null: false
      add :file, :uuid
      add :from, :bigint
      add :created_at, :utc_datetime_usec, null: false
    end

    create index(:work_item_transcript_parts, [:work_item_id, :seq], include: [:size])

    create unique_index(:work_item_transcript_parts, [:work_item_id, :file, :from],
             where: "file IS NOT NULL"
           )
  end
end
