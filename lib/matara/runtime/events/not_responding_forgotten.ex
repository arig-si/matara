defmodule Matara.Runtime.Events.NotRespondingForgotten do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Work.work_item_prefix()
    field :run, :integer
  end
end
