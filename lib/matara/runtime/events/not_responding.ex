defmodule Matara.Runtime.Events.NotResponding do
  @moduledoc false

  use Ecto.Schema

  alias Matara.Work.Ids

  @primary_key false
  embedded_schema do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix()
    field :run, :integer
    field :heard_at, :utc_datetime_usec
    field :not_responding_count, :integer
    field :at, :utc_datetime_usec
  end
end
