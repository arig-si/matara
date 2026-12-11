defmodule Matara.Runtime.Events.RunsUnblocked do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Work.work_item_prefix()
    field :blocker_id, TypeID, prefix: Work.blocker_prefix()
    field :at, :utc_datetime_usec
  end
end
