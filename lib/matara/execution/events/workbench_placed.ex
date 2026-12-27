defmodule Matara.Execution.Events.WorkbenchPlaced do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :session_id, TypeID, prefix: Ids.session_prefix()
    field :workbench_id, TypeID, prefix: Ids.workbench_prefix()
    field :at, :utc_datetime_usec
  end
end
