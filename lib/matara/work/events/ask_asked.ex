defmodule Matara.Work.Events.AskAsked do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :ask_id, TypeID, prefix: Ids.ask_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :asking_work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :asking_station_id, Ecto.UUID
    field :asked_to_kind, Ecto.Enum, values: [:user, :station]
    field :asked_to_id, Ecto.UUID
    field :asked_to_work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :text_id, Ecto.UUID
    field :wait, :boolean
    field :regarding_id, TypeID, prefix: Ids.ask_prefix()
    field :asked_at, :utc_datetime_usec
  end
end
