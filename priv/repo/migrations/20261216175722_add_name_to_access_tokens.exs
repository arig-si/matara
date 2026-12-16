defmodule Matara.Repo.Migrations.AddNameToAccessTokens do
  use Ecto.Migration

  def change do
    alter table(:access_tokens) do
      add :name, :string
    end
  end
end
