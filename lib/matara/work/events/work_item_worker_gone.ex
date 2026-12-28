defmodule Matara.Work.Events.WorkItemWorkerGone do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :worker_reference, :string
    field :reason, :string
    field :gone_at, :utc_datetime_usec
  end
end
