defmodule Matara.Work.Events.BlockerRaised do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :blocker_id, TypeID, prefix: Ids.blocker_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :reason, :string
    field :detail, :string
    field :raised_by, :string
    field :raised_by_station_id, Ecto.UUID
    field :raised_at, :utc_datetime_usec
  end
end
