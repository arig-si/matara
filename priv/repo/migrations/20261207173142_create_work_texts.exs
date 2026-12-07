defmodule Matara.Repo.Migrations.CreateWorkTexts do
  use Ecto.Migration

  @columns [
    {:work_item_views, :request, :request_text_id},
    {:work_item_views, :acceptance, :acceptance_text_id},
    {:work_item_views, :commitment, :commitment_text_id},
    {:work_item_views, :result, :result_text_id},
    {:ask_views, :text, :text_id},
    {:ask_views, :answer, :answer_text_id}
  ]

  def up do
    create table(:work_texts, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :body, :text, null: false
      add :inserted_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create index(:work_texts, [:work_order_id])

    execute """
    CREATE TRIGGER work_texts_immutable
    BEFORE UPDATE ON work_texts
    FOR EACH ROW EXECUTE FUNCTION event_store_immutable()
    """

    for {table, column, text_column} <- @columns do
      alter table(table) do
        add text_column, references(:work_texts, type: :uuid, on_delete: :nothing)
      end

      execute """
      INSERT INTO work_texts (id, work_order_id, body)
      SELECT DISTINCT #{text_id(column)}, work_order_id, #{column}
      FROM #{table} WHERE #{column} IS NOT NULL
      ON CONFLICT (id) DO NOTHING
      """

      execute "UPDATE #{table} SET #{text_column} = #{text_id(column)} WHERE #{column} IS NOT NULL"

      alter table(table) do
        remove column
      end
    end

    execute "ALTER TABLE work_item_views ALTER COLUMN request_text_id SET NOT NULL"
    execute "ALTER TABLE ask_views ALTER COLUMN text_id SET NOT NULL"
  end

  def down do
    for {table, column, text_column} <- @columns do
      alter table(table) do
        add column, :text
      end

      execute """
      UPDATE #{table} SET #{column} = work_texts.body
      FROM work_texts WHERE work_texts.id = #{table}.#{text_column}
      """

      alter table(table) do
        remove text_column
      end
    end

    execute "ALTER TABLE work_item_views ALTER COLUMN request SET NOT NULL"
    execute "ALTER TABLE ask_views ALTER COLUMN text SET NOT NULL"

    drop table(:work_texts)
  end

  defp text_id(column),
    do:
      "encode(substring(sha256(uuid_send(work_order_id) || convert_to(#{column}, 'UTF8')) " <>
        "from 1 for 16), 'hex')::uuid"
end
