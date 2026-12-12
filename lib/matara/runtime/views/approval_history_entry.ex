defmodule Matara.Runtime.Views.ApprovalHistoryEntry do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work

  @primary_key {:seq, :id, autogenerate: true}
  schema "approval_history_entries" do
    field :work_order_id, TypeID, prefix: Work.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Work.work_item_prefix(), type: :uuid
    field :at, :utc_datetime_usec
    field :kind, :string
    field :actor, :map
    field :detail, :map, default: %{}
  end
end
