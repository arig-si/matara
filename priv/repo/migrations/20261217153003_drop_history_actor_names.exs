defmodule Matara.Repo.Migrations.DropHistoryActorNames do
  use Ecto.Migration

  def up do
    execute "UPDATE work_order_history_entries SET actor = actor - 'name'"
    execute "UPDATE approval_history_entries SET actor = actor - 'name'"
  end

  def down, do: :ok
end
