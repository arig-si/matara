defmodule Matara.Repo.Migrations.DeleteRunnerAndRuntimeTokens do
  use Ecto.Migration

  def up do
    execute "DELETE FROM access_tokens WHERE principal LIKE 'runner:%' OR principal LIKE 'runtime:%'"

    execute "DELETE FROM oban_jobs WHERE worker = 'Matara.Runtime.Workers.RunnerTokenCleanup'"

    execute """
    DELETE FROM event_store_skipped_events
    WHERE subscription_id IN (
      SELECT id FROM event_store_subscriptions
      WHERE name IN ('runtime_raised_blockers', 'runtime_cleared_blockers')
    )
    """

    execute """
    DELETE FROM event_store_subscriptions
    WHERE name IN ('runtime_raised_blockers', 'runtime_cleared_blockers')
    """
  end

  def down, do: :ok
end
