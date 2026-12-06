defmodule Matara.Work.Events.WorkOrderSubmitted do
  use Ecto.Schema

  @primary_key false
  embedded_schema do
    field :work_order_id, TypeID, prefix: "wo"
    field :root_work_item_id, TypeID, prefix: "wi"
    field :submitted_by_user_id, Ecto.UUID
  end
end
