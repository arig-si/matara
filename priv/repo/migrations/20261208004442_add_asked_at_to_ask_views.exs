defmodule Matara.Repo.Migrations.AddAskedAtToAskViews do
  use Ecto.Migration

  def change do
    alter table(:ask_views) do
      add :asked_at, :utc_datetime_usec
    end
  end
end
