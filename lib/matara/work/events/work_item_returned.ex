defmodule Matara.Work.Events.WorkItemReturned do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Events.Attachment
  alias Matara.Work.Ids
  alias Matara.Work.WorkItemState

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :result_text_id, Ecto.UUID
    field :attempt, :integer
    field :state, Ecto.Enum, values: WorkItemState.values()
    embeds_many :attachments, Attachment
    embeds_many :bundles, Attachment
  end
end
