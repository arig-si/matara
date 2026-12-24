defmodule Matara.Work.Events.WorkPartCreated do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :key, :string
    field :title, :string
    field :depends_on, {:array, :string}, default: []
    field :position, :integer
    field :created_at, :utc_datetime_usec
  end
end
