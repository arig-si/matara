defmodule Matara.Execution.Events.SessionStarted do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :harness_id, TypeID, prefix: Ids.harness_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :at, :utc_datetime_usec
  end
end
