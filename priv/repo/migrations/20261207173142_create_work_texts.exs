defmodule Matara.Repo.Migrations.CreateWorkTexts do
  use Ecto.Migration

  def change do
    create table(:work_texts, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :work_order_id, :uuid, null: false
      add :body, :text, null: false
      add :inserted_at, :utc_datetime_usec, null: false, default: fragment("now()")
    end

    create index(:work_texts, [:work_order_id])

    execute(
      """
      CREATE TRIGGER work_texts_immutable
      BEFORE UPDATE ON work_texts
      FOR EACH ROW EXECUTE FUNCTION event_store_immutable()
      """,
      "DROP TRIGGER work_texts_immutable ON work_texts"
    )

    alter table(:work_item_views) do
      remove :request, :text, null: false
      remove :acceptance, :text
      remove :commitment, :text
      remove :result, :text
      add :request_text_id, references(:work_texts, type: :uuid), null: false
      add :acceptance_text_id, references(:work_texts, type: :uuid)
      add :commitment_text_id, references(:work_texts, type: :uuid)
      add :result_text_id, references(:work_texts, type: :uuid)
    end

    alter table(:ask_views) do
      remove :text, :text, null: false
      remove :answer, :text
      add :text_id, references(:work_texts, type: :uuid), null: false
      add :answer_text_id, references(:work_texts, type: :uuid)
    end
  end
end
