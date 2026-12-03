defmodule Matara.Repo.Migrations.AddDeletedAtToFloors do
  use Ecto.Migration

  def change do
    alter table(:floors) do
      add :deleted_at, :utc_datetime_usec
    end
  end
end
