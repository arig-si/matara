defmodule Matara.Repo.Migrations.RemoveProfiles do
  use Ecto.Migration

  def change do
    alter table(:stations) do
      remove :profiles, :json, default: fragment("'[]'::json"), null: false
    end

    alter table(:work_item_views) do
      remove :profile, :text
    end
  end
end
