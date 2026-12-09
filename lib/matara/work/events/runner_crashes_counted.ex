defmodule Matara.Work.Events.RunnerCrashesCounted do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :crashes, :integer
    field :reason, :string
    field :run, :integer
  end
end
