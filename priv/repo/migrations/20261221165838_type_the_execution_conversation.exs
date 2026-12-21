defmodule Matara.Repo.Migrations.TypeTheExecutionConversation do
  use Ecto.Migration

  def up do
    alter table(:execution_conversations) do
      add :request_id, :bigint
      add :request_kind, :string
      add :resumable, :boolean, null: false, default: false
      add :system_in_prompt, :boolean, null: false, default: false
      add :session_capabilities, :map, null: false, default: %{}
    end

    execute """
    UPDATE execution_conversations SET
      request_id = (in_flight->>'id')::bigint,
      request_kind = in_flight->>'kind',
      resumable = COALESCE((caps->>'resume')::boolean, false),
      system_in_prompt = COALESCE((caps->>'system_in_prompt')::boolean, false),
      session_capabilities = COALESCE(caps->'session', '{}'::jsonb)
    """

    alter table(:execution_conversations) do
      remove :in_flight
      remove :caps
    end

    drop table(:execution_messages)

    create table(:execution_messages, primary_key: false) do
      add :workbench_id,
          references(:execution_conversations,
            column: :workbench_id,
            type: :uuid,
            on_delete: :delete_all
          ),
          primary_key: true

      add :seq, :bigint, primary_key: true
      add :line, :text, null: false
    end
  end

  def down do
    raise Ecto.MigrationError, "the conversation record cannot be untyped"
  end
end
