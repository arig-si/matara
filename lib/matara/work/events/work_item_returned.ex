defmodule Matara.Work.Events.WorkItemReturned do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.Events.Attachment
  alias Matara.Work.WorkItemState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :returned_by_station_id, Ecto.UUID
    field :result_text_id, Ecto.UUID
    field :attempt, :integer
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :returned_at, :utc_datetime_usec
    embeds_many :attachments, Attachment
    embeds_many :bundles, Attachment
  end
end
