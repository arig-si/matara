defmodule Matara.Repo.Migrations.RenameWorkQuestionsToWorkAsks do
  use Ecto.Migration

  def up, do: rename_domain("question", "ask")
  def down, do: rename_domain("ask", "question")

  defp rename_domain(from, to) do
    old_table = "work_#{from}s"
    new_table = "work_#{to}s"
    old_id = "#{from}_id"
    new_id = "#{to}_id"

    execute("ALTER TABLE #{old_table} RENAME TO #{new_table}")

    for suffix <- ~w(pkey item_id_fkey asking_station_id_fkey asking_item_id_fkey
                     asked_to_item_id_fkey regarding_id_fkey answered_by_user_id_fkey
                     id_not_null item_id_not_null asking_station_id_not_null asking_item_id_not_null
                     asked_to_kind_not_null asked_to_id_not_null text_not_null state_not_null
                     wait_not_null) do
      execute("""
      ALTER TABLE #{new_table}
      RENAME CONSTRAINT #{old_table}_#{suffix} TO #{new_table}_#{suffix}
      """)
    end

    for suffix <- ~w(item_id_id_index asking_item_id_id_index) do
      execute("ALTER INDEX #{old_table}_#{suffix} RENAME TO #{new_table}_#{suffix}")
    end

    execute("""
    UPDATE history_events
    SET kind = CASE kind
          WHEN '#{from}_asked' THEN '#{to}_asked'
          WHEN '#{from}_answered' THEN '#{to}_answered'
          WHEN '#{from}_closed' THEN '#{to}_closed'
          ELSE kind
        END,
        detail = CASE WHEN detail ? '#{old_id}'
          THEN (detail - '#{old_id}') || jsonb_build_object('#{new_id}', detail->'#{old_id}')
          ELSE detail
        END
    WHERE kind IN ('#{from}_asked', '#{from}_answered', '#{from}_closed')
       OR detail ? '#{old_id}'
    """)

    # Only Wanted events use these fields as enum values. Other events can carry
    # user-authored reasons, including text equal to an enum value.
    for key <- ~w(reason old_reason) do
      execute("""
      UPDATE history_events
      SET detail = jsonb_set(detail, '{#{key}}', to_jsonb('#{to}'::text))
      WHERE kind = 'wanted_changed' AND detail->>'#{key}' = '#{from}'
      """)
    end

    execute("""
    UPDATE work_items
    SET wanted = (CASE WHEN wanted ? '#{old_id}'
          THEN (wanted - '#{old_id}') || jsonb_build_object('#{new_id}', wanted->'#{old_id}')
          ELSE wanted
        END) || CASE WHEN wanted->>'reason' = '#{from}'
          THEN jsonb_build_object('reason', '#{to}'::text)
          ELSE '{}'::jsonb
        END
    WHERE wanted ? '#{old_id}' OR wanted->>'reason' = '#{from}'
    """)
  end
end
