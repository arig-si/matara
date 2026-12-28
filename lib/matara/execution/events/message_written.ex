defmodule Matara.Execution.Events.MessageWritten do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :harness_id, TypeID, prefix: Ids.harness_prefix()
    field :text, :string
    field :at, :utc_datetime_usec
  end
end
