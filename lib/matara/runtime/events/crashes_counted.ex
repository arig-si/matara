defmodule Matara.Runtime.Events.CrashesCounted do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Work.work_item_prefix()
    field :crashes, :integer
    field :reason, :string
    field :run, :integer
  end
end
