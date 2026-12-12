defmodule Matara.Repo.Migrations.DeleteRunBoundRunnerTokens do
  use Ecto.Migration

  def up, do: execute("DELETE FROM access_tokens WHERE principal LIKE 'runner:%/%'")

  def down, do: :ok
end
