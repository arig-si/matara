defmodule Matara.Repo.Migrations.DropRegardingIdFromAskViews do
  use Ecto.Migration

  def change do
    alter table(:ask_views) do
      remove :regarding_id, :uuid
    end
  end
end
