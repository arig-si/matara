defmodule Matara.Work.Events.WorkItemRejected do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.WorkItemState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :reason_text_id, Ecto.UUID
    field :attempt, :integer
    field :rejected_by_user_id, Ecto.UUID
    field :rejected_by_station_id, Ecto.UUID
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :rejected_at, :utc_datetime_usec
  end
end
