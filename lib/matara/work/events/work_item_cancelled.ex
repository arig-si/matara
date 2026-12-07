defmodule Matara.Work.Events.WorkItemCancelled do
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :cancelled_with, TypeID, prefix: Ids.work_item_prefix()
    field :reason_text_id, Ecto.UUID
    field :cancelled_by_user_id, Ecto.UUID
  end
end
