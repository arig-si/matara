defmodule Matara.Work.Events.WorkItemWorkerAssigned do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :worker, :string
    field :worker_reference, :string
    field :assigned_at, :utc_datetime_usec
  end
end
