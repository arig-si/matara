defmodule Matara.Runtime.Events.NotRespondingForgotten do
  @moduledoc false

  use Matara.Schema, :event

  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :run, :integer
  end
end
