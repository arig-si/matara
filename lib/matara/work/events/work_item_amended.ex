defmodule Matara.Work.Events.WorkItemAmended do
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :reply, :string
    field :title, :string
    field :request, :string
    field :acceptance, :string
    field :rounds_reset, :boolean
    field :amended_by_user_id, Ecto.UUID
  end
end
