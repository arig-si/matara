defmodule Matara.Execution.Events.WorkbenchWaitStarted do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :session_id, TypeID, prefix: Ids.session_prefix()
    field :reason, :string
    field :at, :utc_datetime_usec
  end
end
