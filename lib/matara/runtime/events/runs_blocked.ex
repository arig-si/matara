defmodule Matara.Runtime.Events.RunsBlocked do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :blocker_id, TypeID, prefix: Ids.blocker_prefix()
    field :reason, Ecto.Enum, values: [:gave_up, :crashes, :not_responding, :image_incompatible]
    field :detail, :string
    field :run, :integer
  end
end
