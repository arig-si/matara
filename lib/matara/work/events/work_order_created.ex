defmodule Matara.Work.Events.WorkOrderCreated do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :floor_id, Ecto.UUID
    field :revision_id, Ecto.UUID
    field :customer_id, Ecto.UUID
    field :due_on, :date
  end
end
