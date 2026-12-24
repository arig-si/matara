defmodule Matara.Work.Events.WorkPartUpdated do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.WorkPartState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :key, :string
    field :title, :string
    field :state, Ecto.Enum, values: WorkPartState.values()
    field :depends_on, {:array, :string}
    field :updated_at, :utc_datetime_usec
  end
end
