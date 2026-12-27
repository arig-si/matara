defmodule Matara.Repo.Migrations.AddShortNameToExtensions do
  use Ecto.Migration

  def change do
    alter table(:extensions) do
      add :short_name, :text
    end

    create unique_index(:extensions, [:short_name])
  end
end
