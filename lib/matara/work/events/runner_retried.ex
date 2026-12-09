defmodule Matara.Work.Events.RunnerRetried do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix()
    field :released, Ecto.Enum, values: [:gave_up, :crashes, :not_responding, :image_incompatible]
    field :retried_by_user_id, Ecto.UUID
    field :reason_text_id, Ecto.UUID
    field :at, :utc_datetime_usec
  end
end
