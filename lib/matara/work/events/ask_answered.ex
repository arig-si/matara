defmodule Matara.Work.Events.AskAnswered do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :ask_id, TypeID, prefix: Ids.ask_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :answer_text_id, Ecto.UUID
    field :answered_by_user_id, Ecto.UUID
    field :answered_by_station_id, Ecto.UUID
    field :answered_at, :utc_datetime_usec
  end
end
