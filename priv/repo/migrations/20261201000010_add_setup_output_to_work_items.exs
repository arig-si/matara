defmodule Matara.Repo.Migrations.AddSetupOutputToWorkItems do
  use Ecto.Migration

  def change do
    alter table(:work_items) do
      add :setup_output_ciphertext, :text
    end
  end
end
