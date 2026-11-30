defmodule Matara.Repo.Migrations.CreateInitialSchema do
  use Ecto.Migration

  def change do
    execute "CREATE EXTENSION IF NOT EXISTS citext", ""

    create table(:users) do
      add :email, :citext, null: false
      add :hashed_password, :string
      add :confirmed_at, :utc_datetime
      add :role, :string, null: false, default: "viewer"

      timestamps(type: :utc_datetime)
    end

    create unique_index(:users, [:email])

    create constraint(:users, :valid_user_role,
             check: "role IN ('owner', 'admin', 'member', 'viewer')"
           )

    create table(:users_tokens) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :token, :binary, null: false
      add :context, :string, null: false
      add :sent_to, :string
      add :authenticated_at, :utc_datetime

      timestamps(type: :utc_datetime, updated_at: false)
    end

    create index(:users_tokens, [:user_id])
    create unique_index(:users_tokens, [:context, :token])

    create table(:access_tokens) do
      add :kind, :string, null: false
      add :subject_id, :uuid
      add :digest, :binary, null: false
    end

    create constraint(:access_tokens, :valid_token_kind,
             check:
               "(kind = 'runtime' AND subject_id IS NULL) OR " <>
                 "(kind IN ('person', 'runner') AND subject_id IS NOT NULL)"
           )

    create unique_index(:access_tokens, [:digest])

    create table(:floors) do
      add :name, :text, null: false
      add :top_group_name, :text, null: false
    end

    create unique_index(:floors, [:name])

    create table(:revisions) do
      add :floor_id, references(:floors, on_delete: :delete_all), null: false
      add :frozen, :boolean, null: false, default: false
      add :runtime, :json, null: false, default: fragment("'{}'::json")
      add :number, :bigint, null: false
      add :handoff_rounds, :bigint, default: 5, null: false
      add :load_on_start, {:array, :text}, default: [], null: false
    end

    create index(:revisions, [:floor_id, :id])
    create unique_index(:revisions, [:id, :floor_id])
    create unique_index(:revisions, [:floor_id, :number])
    create constraint(:revisions, :runtime_is_object, check: "json_typeof(runtime) = 'object'")

    alter table(:floors) do
      add :default_revision_id, references(:revisions, with: [id: :floor_id])
    end

    create table(:station_groups) do
      add :revision_id, references(:revisions, on_delete: :delete_all), null: false
      add :name, :text, null: false
      add :position, :bigint, default: 0, null: false
    end

    create unique_index(:station_groups, [:revision_id, :id])

    create table(:stations) do
      add :revision_id, references(:revisions, on_delete: :delete_all), null: false

      add :group_id, references(:station_groups, with: [revision_id: :revision_id]), null: false

      add :name, :text, null: false
      add :prompt, :text
      add :title, :text
      add :job, :text
      add :position, :bigint, default: 0, null: false
      add :skills, {:array, :text}, default: [], null: false
      add :profiles, :json, default: fragment("'[]'::json"), null: false
    end

    create index(:stations, [:revision_id, :id])
    create index(:stations, [:group_id, :revision_id])
    create unique_index(:stations, [:group_id, :id])
    create unique_index(:stations, [:revision_id, :name])

    alter table(:station_groups) do
      add :parent_group_id, references(:station_groups, with: [revision_id: :revision_id])
      add :root_station_id, references(:stations, with: [id: :group_id])
    end

    create unique_index(:station_groups, [:revision_id, :name])
    create unique_index(:station_groups, [:revision_id], where: "parent_group_id IS NULL")

    create table(:files) do
      add :floor_id, references(:floors, on_delete: :delete_all), null: false
      add :sha256, :text, null: false
      add :media_type, :text, null: false, default: "application/octet-stream"
      add :size, :bigint, null: false
    end

    create unique_index(:files, [:floor_id, :sha256])

    create table(:skills) do
      add :floor_id, :uuid, null: false

      add :revision_id,
          references(:revisions, with: [floor_id: :floor_id], on_delete: :delete_all),
          null: false

      add :name, :text, null: false

      add :file_sha256,
          references(:files,
            column: :sha256,
            type: :text,
            with: [floor_id: :floor_id],
            on_delete: :delete_all
          ),
          null: false
    end

    create unique_index(:skills, [:revision_id, :name])
    create index(:skills, [:floor_id, :file_sha256])

    create table(:work_orders) do
      add :revision_id, references(:revisions), null: false
      add :submitted_by_user_id, references(:users), null: false
      add :customer_id, references(:users)
      add :due_on, :date
    end

    create index(:work_orders, [:revision_id])

    create table(:work_repositories) do
      add :order_id, references(:work_orders, on_delete: :delete_all), null: false
      add :name, :text, collation: "C", null: false
      add :deliverable, :boolean, null: false, default: false
    end

    create unique_index(:work_repositories, [:order_id, :name])

    create table(:work_items) do
      add :order_id, references(:work_orders, on_delete: :delete_all), null: false
      add :parent_id, references(:work_items)
      add :station_id, references(:stations), null: false
      add :request, :text
      add :state, :text, null: false
      add :attempt, :integer, null: false
      add :cursor, :bigint, null: false, default: 0
      add :budget_nano, :bigint, null: false
      add :own_spend_nano, :bigint, null: false
      add :spent_nano, :bigint, null: false
      add :held_kind, :text
      add :held_detail, :text
      add :hold_baseline, :map, default: %{}, null: false
      add :wanted, :map, null: false
      add :actual, :map
      add :heard, :map
      add :direct_heartbeat, :boolean, null: false, default: false
      add :parked, :map
      add :not_responding, :map
      add :silences, :integer, default: 0, null: false
      add :session, :map
      add :result, :text
      add :title, :text, null: false
      add :acceptance, :text
      add :profile, :text
      add :attachments, {:array, :map}, null: false, default: []
      add :returned_attachments, {:array, :map}, null: false, default: []
      add :push_back_count, :integer, null: false, default: 0
      add :customer_station_id, references(:stations)
      add :commitment, :text
      add :returned_attempt, :integer
      add :transcript_bytes, :bigint, null: false, default: 0
      add :cancelled_children_count, :bigint, null: false, default: 0
    end

    create index(:work_items, [:order_id, :id])
    create index(:work_items, [:station_id, :order_id])
    create index(:work_items, [:parent_id])
    create index(:work_items, [:customer_station_id, :order_id])

    alter table(:work_orders) do
      add :root_item_id, references(:work_items, on_delete: :nilify_all)
    end

    create table(:work_questions) do
      add :item_id, references(:work_items, on_delete: :delete_all), null: false
      add :asking_station_id, references(:stations), null: false
      add :asking_item_id, references(:work_items, on_delete: :delete_all), null: false
      add :asked_to_item_id, references(:work_items, on_delete: :delete_all)
      add :asked_to_kind, :text, null: false
      add :asked_to_id, :uuid, null: false
      add :text, :text, null: false
      add :state, :text, null: false, default: "open"
      add :wait, :boolean, null: false, default: false
      add :regarding_id, references(:work_questions)
      add :answer, :text
      add :answered_at, :utc_datetime_usec
    end

    create index(:work_questions, [:item_id, :id])
    create index(:work_questions, [:asking_item_id, :id])

    create table(:work_spend_reports) do
      add :item_id, references(:work_items, on_delete: :delete_all), null: false
      add :station_id, references(:stations), null: false
      add :amount_nano, :bigint, null: false
      add :input_tokens, :bigint
      add :output_tokens, :bigint
      add :cache_read_tokens, :bigint
      add :cache_write_tokens, :bigint
      add :model, :text
      add :estimate, :boolean

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create index(:work_spend_reports, [:item_id, :id])

    create table(:history_counter) do
      add :seq, :bigint, null: false
    end

    create unique_index(:history_counter, ["(true)"])

    create table(:work_transcript_parts) do
      add :seq, :bigserial, null: false
      add :work_item_id, references(:work_items), null: false
      add :station_id, references(:stations), null: false
      add :attempt, :integer, null: false
      add :turn, :integer, null: false
      add :jsonl, :binary, null: false
      add :size, :integer, null: false
      add :file, :uuid
      add :from, :bigint
      add :created_at, :utc_datetime_usec, null: false
    end

    create unique_index(:work_transcript_parts, [:seq])
    create index(:work_transcript_parts, [:work_item_id, :attempt, :seq])

    create unique_index(:work_transcript_parts, [:work_item_id, :file, :from],
             where: "file IS NOT NULL"
           )

    execute("INSERT INTO history_counter (seq) VALUES (0)", "DELETE FROM history_counter")

    create table(:history_events) do
      add :seq, :bigint, null: false
      add :order_id, references(:work_orders), null: false
      add :item_id, references(:work_items), null: false
      add :at, :utc_datetime_usec, null: false
      add :kind, :text, null: false
      add :actor, :map, null: false
      add :target_station_id, :uuid
      add :from_state, :text
      add :to_state, :text
      add :attempt, :integer, null: false
      add :detail, :map, null: false
    end

    create unique_index(:history_events, [:seq])
    create index(:history_events, [:order_id, :seq])
    create index(:history_events, [:item_id, :seq])

    create table(:work_rejections) do
      add :item_id, references(:work_items, on_delete: :delete_all), null: false
      add :attempt, :integer, null: false
      add :reason, :text, null: false
      add :person_id, references(:users)
      add :station_id, references(:stations)
    end

    create unique_index(:work_rejections, [:item_id, :attempt])
  end
end
