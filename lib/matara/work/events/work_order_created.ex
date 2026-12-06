defmodule Matara.Work.Events.WorkOrderCreated do
  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :work_order_id, TypeID, prefix: "wo"
    field :floor_id, Ecto.UUID
    field :revision_id, Ecto.UUID
    field :customer_id, Ecto.UUID
    field :due_on, :date
  end
end
