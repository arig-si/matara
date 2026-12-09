defmodule Matara.Work.Events.WorkItemBudgetChanged do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :delta_nano, :integer
    field :old_nano, :integer
    field :new_nano, :integer
    field :changed_by_user_id, Ecto.UUID
  end
end
