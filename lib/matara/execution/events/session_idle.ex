defmodule Matara.Execution.Events.SessionIdle do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :harness_id, TypeID, prefix: Ids.harness_prefix()
    field :outcome, Ecto.Enum, values: [:done, :failed, :interrupted]
    field :error, :string
    field :text, :string
    field :at, :utc_datetime_usec
  end
end
