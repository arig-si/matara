defmodule Matara.Repo.Migrations.AddTitleToExtensions do
  use Ecto.Migration

  def change do
    alter table(:extensions) do
      add :title, :text, null: false
    end
  end
end
