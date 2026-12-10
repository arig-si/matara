defmodule Matara.Work.Events.WorkItemAmended do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids
  alias Matara.Work.WorkItemState

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :reply_text_id, Ecto.UUID
    field :title, :string
    field :request_text_id, Ecto.UUID
    field :acceptance_text_id, Ecto.UUID
    field :rounds_reset, :boolean
    field :amended_by_user_id, Ecto.UUID
    field :state, Ecto.Enum, values: WorkItemState.values()
  end
end
