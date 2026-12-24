defmodule Matara.Repo.Migrations.CreateExtensionStorageEntries do
  use Ecto.Migration

  def change do
    create table(:extension_storage_entries, primary_key: false) do
      add :extension_identifier,
          references(:extensions, column: :identifier, type: :text, on_delete: :delete_all),
          primary_key: true,
          collation: "C"

      add :key, :text, primary_key: true, collation: "C"
      add :secret, :boolean, null: false
      add :ciphertext, :binary, null: false
      add :updated_at, :utc_datetime_usec, null: false
    end
  end
end
