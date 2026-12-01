defmodule Matara.Repo.Migrations.CreateExtensionsAndStationDeclarations do
  use Ecto.Migration

  def change do
    create table(:extensions, primary_key: false) do
      add :identifier, :text, primary_key: true, collation: "C"
      add :address, :text, null: false
      add :ciphertext, :binary, null: false
      add :registered_at, :utc_datetime_usec, null: false
    end

    alter table(:stations) do
      add :extensions, :map, null: false, default: %{}
      add :setup, :text
    end
  end
end
