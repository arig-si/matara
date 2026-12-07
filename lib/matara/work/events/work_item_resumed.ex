defmodule Matara.Work.Events.WorkItemResumed do
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :spent_nano, :integer
    field :budget_nano, :integer
  end
end
