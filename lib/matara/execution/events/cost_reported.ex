defmodule Matara.Execution.Events.CostReported do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :session_id, TypeID, prefix: Ids.session_prefix()
    field :amount_nano, :integer
    field :model, :string
    field :at, :utc_datetime_usec
  end
end
