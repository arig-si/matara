defmodule Matara.Work.Events.RunnerRunDecided do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :run, :integer
    field :cause, Ecto.Enum, values: [:not_responding, :retried]
  end
end
