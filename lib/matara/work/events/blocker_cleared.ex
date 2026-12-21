defmodule Matara.Work.Events.BlockerCleared do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :blocker_id, TypeID, prefix: Ids.blocker_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :cleared_by_user_id, Ecto.UUID
    field :cleared_by_station_id, Ecto.UUID
    field :cleared_by, :string
    field :cleared_at, :utc_datetime_usec
    field :reason_text_id, Ecto.UUID
  end
end
