defmodule Matara.CustomerMcp.TaskRow do
  @moduledoc false
  use Ecto.Schema

  @primary_key {:id, :binary_id, autogenerate: false}
  schema "customer_mcp_tasks" do
    field :person_id, :binary_id
    field :creator_token_id, :binary_id
    field :work_order_id, :binary_id
    field :on, {:array, :string}
    field :timeout_seconds, :integer
    field :after_seq, :integer
    field :created_at, :utc_datetime_usec
    field :last_updated_at, :utc_datetime_usec
    field :deadline_at, :utc_datetime_usec
    field :expires_at, :utc_datetime_usec
    field :status, :string
    field :tool_result, :map
    field :rpc_error, :map
    field :lease_id, :binary_id
    field :lease_until, :utc_datetime_usec
  end
end
