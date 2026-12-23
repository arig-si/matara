defmodule Matara.Work.Events.WorkOrderCreated do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :floor_id, TypeID, prefix: Ids.floor_prefix()
    field :revision_id, TypeID, prefix: Ids.revision_prefix()
    field :customer_id, Ecto.UUID
    field :due_on, :date
  end
end
