defmodule Matara.Execution.Events.SessionClosed do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :session_id, TypeID, prefix: Ids.session_prefix()
    field :failure_reason, :string
    field :failure_detail, :string
    field :at, :utc_datetime_usec
  end
end
