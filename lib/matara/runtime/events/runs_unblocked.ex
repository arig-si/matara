defmodule Matara.Runtime.Events.RunsUnblocked do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :blocker_id, TypeID, prefix: Ids.blocker_prefix()
    field :at, :utc_datetime_usec
  end
end
