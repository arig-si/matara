defmodule Matara.Work.Views.WorkItemInbox do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_inboxes" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :parent_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :station_id, Ecto.UUID
    field :customer_station_id, Ecto.UUID

    field :state, Ecto.Enum,
      values: [:in_handoff, :pushed_back, :in_work, :paused, :in_review, :accepted, :cancelled]

    field :read_up_to, :integer, default: 0
  end
end
