defmodule Matara.Work.Events.WorkItemCommitted do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.WorkItemState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :committed_by_station_id, Ecto.UUID
    field :understanding_text_id, Ecto.UUID
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :committed_at, :utc_datetime_usec
  end
end
