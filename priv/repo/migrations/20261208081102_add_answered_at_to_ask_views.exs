defmodule Matara.Repo.Migrations.AddAnsweredAtToAskViews do
  use Ecto.Migration

  def change do
    alter table(:ask_views) do
      add :answered_at, :utc_datetime_usec
    end
  end
end
