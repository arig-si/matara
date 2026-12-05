defmodule Matara.Repo.Migrations.AddApprovalDetailToHistoryEvents do
  use Ecto.Migration

  def up do
    execute("""
    UPDATE history_events AS event
    SET detail = event.detail || jsonb_strip_nulls(jsonb_build_object(
          'tool_name', request.tool_name,
          'action', CASE WHEN event.kind = 'approval_request_answered' THEN request.action END
        ))
    FROM approval_requests AS request
    WHERE event.kind IN
            ('approval_request_raised', 'approval_request_answered', 'approval_request_closed')
      AND event.item_id = request.item_id
      AND (event.detail->>'approval_request_id')::uuid = request.id
    """)
  end

  def down, do: :ok
end
