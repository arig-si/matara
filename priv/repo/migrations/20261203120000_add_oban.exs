defmodule Matara.Repo.Migrations.AddOban do
  use Ecto.Migration

  def up, do: Oban.Migration.up(version: 14)

  # Going down to version 1 drops all of Oban's tables.
  def down, do: Oban.Migration.down(version: 1)
end
