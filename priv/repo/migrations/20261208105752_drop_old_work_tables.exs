defmodule Matara.Repo.Migrations.DropOldWorkTables do
  use Ecto.Migration

  def up do
    execute """
    DROP TABLE work_asks, approval_requests, approval_sessions, work_rejections,
      history_events, history_counter, work_transcript_parts, work_spend_reports,
      work_repositories, work_items, work_orders
    """
  end
end
