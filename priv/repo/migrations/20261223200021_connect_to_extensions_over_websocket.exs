defmodule Matara.Repo.Migrations.ConnectToExtensionsOverWebsocket do
  use Ecto.Migration

  def change do
    alter table(:extensions) do
      remove :address, :text, null: false, default: ""
      add :websocket_url, :text, null: false, default: ""
      add :enabled, :boolean, null: false, default: false
    end

    execute "ALTER TABLE extensions ALTER COLUMN websocket_url DROP DEFAULT",
            "ALTER TABLE extensions ALTER COLUMN websocket_url SET DEFAULT ''"
  end
end
