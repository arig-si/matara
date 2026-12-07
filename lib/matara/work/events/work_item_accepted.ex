defmodule Matara.Work.Events.WorkItemAccepted do
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :attempt, :integer
    field :accepted_by_user_id, Ecto.UUID
  end
end
