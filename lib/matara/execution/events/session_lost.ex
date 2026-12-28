defmodule Matara.Execution.Events.SessionLost do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :harness_id, TypeID, prefix: Ids.harness_prefix()
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :reason, Ecto.Enum, values: [:not_resumed, :workbench_gone]
    field :at, :utc_datetime_usec
  end
end
