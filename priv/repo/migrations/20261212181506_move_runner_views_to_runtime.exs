defmodule Matara.Repo.Migrations.MoveRunnerViewsToRuntime do
  use Ecto.Migration

  def change do
    rename table(:work_item_runners), to: table(:current_runs)
    rename table(:current_runs), :silences, to: :not_responding_count

    execute(
      "ALTER INDEX work_item_runners_pkey RENAME TO current_runs_pkey",
      "ALTER INDEX current_runs_pkey RENAME TO work_item_runners_pkey"
    )

    execute(
      "ALTER INDEX work_item_runners_work_order_id_index RENAME TO current_runs_work_order_id_index",
      "ALTER INDEX current_runs_work_order_id_index RENAME TO work_item_runners_work_order_id_index"
    )

    execute(
      "ALTER INDEX work_item_runners_running_index RENAME TO current_runs_running_index",
      "ALTER INDEX current_runs_running_index RENAME TO work_item_runners_running_index"
    )
  end
end
