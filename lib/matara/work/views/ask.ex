defmodule Matara.Work.Views.Ask do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids
  alias Matara.Work.Text

  @primary_key {:id, TypeID, prefix: Ids.ask_prefix(), type: :uuid}
  schema "ask_views" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :asking_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :asking_station_id, Ecto.UUID
    field :asked_to_kind, Ecto.Enum, values: [:user, :station]
    field :asked_to_id, Ecto.UUID
    field :asked_to_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    belongs_to :text, Text, type: Ecto.UUID
    field :wait, :boolean
    field :regarding_id, TypeID, prefix: Ids.ask_prefix(), type: :uuid
    field :state, Ecto.Enum, values: [:open, :answered, :closed], default: :open
    belongs_to :answer_text, Text, type: Ecto.UUID
    field :answered_by_user_id, Ecto.UUID
    field :answered_at, :utc_datetime_usec
    field :close_reason, Ecto.Enum, values: [:accepted, :cancelled]
    field :asked_at, :utc_datetime_usec
  end
end
