defmodule Matara.Work.Events.WorkItemPushedBack do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids
  alias Matara.Work.WorkItemState

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :reasons_text_id, Ecto.UUID
    field :round, :integer
    field :rounds, :integer
    field :state, Ecto.Enum, values: WorkItemState.values()
  end
end
