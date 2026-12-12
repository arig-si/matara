defmodule Matara.Repo.Migrations.RenameCurrentRunsActualToState do
  use Ecto.Migration

  def change do
    rename table(:current_runs), :actual, to: :state
  end
end
