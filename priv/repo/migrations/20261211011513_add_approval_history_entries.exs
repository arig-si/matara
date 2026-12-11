defmodule Matara.Repo.Migrations.AddApprovalHistoryEntries do
  use Ecto.Migration

  def up do
    execute("CREATE SEQUENCE history_seq")

    execute(
      "SELECT setval('history_seq', COALESCE((SELECT max(seq) FROM work_order_history_entries), 0) + 1, false)"
    )

    execute(
      "ALTER TABLE work_order_history_entries ALTER COLUMN seq SET DEFAULT nextval('history_seq')"
    )

    execute("DROP SEQUENCE work_order_history_entries_seq_seq")

    create table(:approval_history_entries, primary_key: false) do
      add :seq, :bigint, primary_key: true, default: fragment("nextval('history_seq')")
      add :work_order_id, :uuid, null: false
      add :work_item_id, :uuid, null: false
      add :at, :utc_datetime_usec, null: false
      add :kind, :text, null: false
      add :actor, :map, null: false
      add :detail, :map, null: false, default: %{}
    end

    create index(:approval_history_entries, [:work_order_id, :seq])

    execute("""
    INSERT INTO approval_history_entries (seq, work_order_id, work_item_id, at, kind, actor, detail)
    SELECT seq, work_order_id, work_item_id, at, kind, actor, detail
    FROM work_order_history_entries
    WHERE kind LIKE 'approval_%'
    """)

    execute("DELETE FROM work_order_history_entries WHERE kind LIKE 'approval_%'")
  end

  def down do
    execute("""
    INSERT INTO work_order_history_entries (seq, work_order_id, work_item_id, at, kind, actor, detail)
    SELECT seq, work_order_id, work_item_id, at, kind, actor, detail
    FROM approval_history_entries
    """)

    drop table(:approval_history_entries)

    execute(
      "CREATE SEQUENCE work_order_history_entries_seq_seq OWNED BY work_order_history_entries.seq"
    )

    execute(
      "SELECT setval('work_order_history_entries_seq_seq', COALESCE((SELECT max(seq) FROM work_order_history_entries), 0) + 1, false)"
    )

    execute(
      "ALTER TABLE work_order_history_entries ALTER COLUMN seq SET DEFAULT nextval('work_order_history_entries_seq_seq')"
    )

    execute("DROP SEQUENCE history_seq")
  end
end
