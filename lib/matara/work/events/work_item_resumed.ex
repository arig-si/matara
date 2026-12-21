defmodule Matara.Work.Events.WorkItemResumed do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.WorkItemState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :spent_nano, :integer
    field :budget_nano, :integer
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :resumed_at, :utc_datetime_usec
  end
end
