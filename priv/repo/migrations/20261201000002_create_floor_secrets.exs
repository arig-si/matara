defmodule Matara.Repo.Migrations.CreateFloorSecrets do
  use Ecto.Migration

  def change do
    create table(:floor_secrets, primary_key: false) do
      add :floor_id, references(:floors, type: :binary_id, on_delete: :delete_all),
        primary_key: true

      add :name, :text, primary_key: true, collation: "C"
      add :ciphertext, :binary, null: false
      add :last_set_at, :utc_datetime_usec, null: false
    end
  end
end
