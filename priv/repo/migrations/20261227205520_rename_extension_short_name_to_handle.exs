defmodule Matara.Repo.Migrations.RenameExtensionShortNameToHandle do
  use Ecto.Migration

  def change do
    rename table(:extensions), :short_name, to: :handle

    execute "ALTER INDEX extensions_short_name_index RENAME TO extensions_handle_index",
            "ALTER INDEX extensions_handle_index RENAME TO extensions_short_name_index"

    execute """
            UPDATE extensions
            SET handle = made.handle
            FROM (
              SELECT DISTINCT ON (handle) identifier, handle
              FROM (
                SELECT identifier, registered_at,
                  left(regexp_replace(lower(title), '[^a-z0-9]', '_', 'g'), 32) AS handle
                FROM extensions
                WHERE handle IS NULL
              ) AS candidates
              ORDER BY handle, registered_at, identifier
            ) AS made
            WHERE extensions.identifier = made.identifier
              AND NOT EXISTS (SELECT 1 FROM extensions AS other WHERE other.handle = made.handle)
            """,
            ""
  end
end
