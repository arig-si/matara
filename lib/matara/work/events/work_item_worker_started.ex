defmodule Matara.Work.Events.WorkItemWorkerStarted do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :worker_reference, :string
    field :started_at, :utc_datetime_usec
  end
end
