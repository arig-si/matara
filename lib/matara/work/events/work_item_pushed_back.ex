defmodule Matara.Work.Events.WorkItemPushedBack do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.WorkItemState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :pushed_back_by_station_id, Ecto.UUID
    field :reasons_text_id, Ecto.UUID
    field :round, :integer
    field :rounds, :integer
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :pushed_back_at, :utc_datetime_usec
  end
end
