defmodule Matara.Work.Events.WorkItemCreated do
  @moduledoc false

  use Matara.Schema, :event

  alias Matara.Work.Events.Attachment
  alias Matara.Work.WorkItemState

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :parent_id, TypeID, prefix: Ids.work_item_prefix()
    field :station_id, Ecto.UUID
    field :customer_station_id, Ecto.UUID
    field :created_by_user_id, Ecto.UUID
    field :title, :string
    field :request_text_id, Ecto.UUID
    field :acceptance_text_id, Ecto.UUID
    field :profile, :string
    field :budget_nano, :integer
    field :state, Ecto.Enum, values: WorkItemState.values()
    field :created_at, :utc_datetime_usec
    embeds_many :attachments, Attachment
  end
end
