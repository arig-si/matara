defmodule Matara.Work.Events.WorkItemAmended do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.WorkItemState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :reply_text_id, Ecto.UUID
    field :title, :string
    field :request_text_id, Ecto.UUID
    field :acceptance_text_id, Ecto.UUID
    field :rounds_reset, :boolean
    field :amended_by_user_id, Ecto.UUID
    field :amended_by_station_id, Ecto.UUID
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :amended_at, :utc_datetime_usec
  end
end
