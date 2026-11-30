defmodule Matara.Repo.Migrations.AddAnsweredByUserIdToWorkQuestions do
  use Ecto.Migration

  def change do
    alter table(:work_questions) do
      add :answered_by_user_id, references(:users)
    end
  end
end
