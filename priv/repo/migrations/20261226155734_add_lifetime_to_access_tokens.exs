defmodule Matara.Repo.Migrations.AddLifetimeToAccessTokens do
  use Ecto.Migration

  def change do
    alter table(:access_tokens) do
      add :expires_at, :utc_datetime_usec
      add :revoked_at, :utc_datetime_usec
      timestamps(type: :utc_datetime_usec, default: fragment("now()"))
    end
  end
end
