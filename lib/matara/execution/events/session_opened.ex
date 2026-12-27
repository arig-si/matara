defmodule Matara.Execution.Events.SessionOpened do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :session_id, TypeID, prefix: Ids.session_prefix()
    field :restarted, :boolean
    field :at, :utc_datetime_usec
  end
end
