defmodule Matara.Repo.Migrations.CreateCustomerMcpRuntime do
  use Ecto.Migration

  def change do
    create table(:customer_mcp_tasks, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :person_id, references(:users, on_delete: :delete_all), null: false
      add :work_order_id, references(:work_orders, on_delete: :delete_all), null: false
      add :creator_token_id, :uuid, null: false
      add :on, {:array, :text}, null: false
      add :timeout_seconds, :integer, null: false
      add :after_seq, :bigint, null: false
      add :created_at, :utc_datetime_usec, null: false
      add :last_updated_at, :utc_datetime_usec, null: false
      add :deadline_at, :utc_datetime_usec, null: false
      add :expires_at, :utc_datetime_usec, null: false
      add :status, :text, null: false
      add :tool_result, :map
      add :rpc_error, :map
      add :lease_id, :uuid
      add :lease_until, :utc_datetime_usec
    end

    create constraint(:customer_mcp_tasks, :valid_wait,
             check: """
             timeout_seconds BETWEEN 1 AND 3600 AND after_seq >= 0
             AND cardinality("on") BETWEEN 1 AND 3
             AND "on" <@ ARRAY['needs_you', 'trouble', 'state_change']
             AND array_position("on", NULL) IS NULL
             AND deadline_at = created_at + timeout_seconds * interval '1 second'
             AND expires_at = deadline_at + interval '24 hours'
             AND last_updated_at >= created_at AND last_updated_at < expires_at
             """
           )

    create constraint(:customer_mcp_tasks, :valid_outcome,
             check: """
             ((status = 'completed' AND tool_result IS NOT NULL AND rpc_error IS NULL
                 AND tool_result @> '{"resultType":"complete"}')
               OR (status = 'failed' AND rpc_error IS NOT NULL AND tool_result IS NULL
                 AND jsonb_typeof(rpc_error) = 'object')
               OR (status IN ('working', 'cancelled') AND tool_result IS NULL AND rpc_error IS NULL))
             AND ((lease_id IS NULL AND lease_until IS NULL)
               OR (status = 'working' AND lease_id IS NOT NULL AND lease_until IS NOT NULL))
             """
           )

    create index(:customer_mcp_tasks, [:person_id, :status])
    create index(:customer_mcp_tasks, [:work_order_id])
    create index(:customer_mcp_tasks, [:expires_at, :id])

    create index(:customer_mcp_tasks, ["lease_until NULLS FIRST", :id],
             name: :customer_mcp_tasks_claim_index,
             where: "status = 'working'"
           )

    create table(:customer_mcp_admissions, primary_key: false) do
      add :person_id, references(:users, on_delete: :delete_all), primary_key: true
    end

    create table(:customer_mcp_rates, primary_key: false) do
      add :person_id, references(:users, on_delete: :delete_all), primary_key: true
      add :class, :text, primary_key: true
      add :minute, :bigint, null: false
      add :calls, :integer, null: false
    end

    create constraint(:customer_mcp_rates, :valid_rate,
             check: """
             (class = 'tool' AND calls BETWEEN 1 AND 120)
             OR (class = 'task' AND calls BETWEEN 1 AND 600)
             """
           )
  end
end
