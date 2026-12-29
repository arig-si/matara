defmodule Matara.LlmWorkers.LlmWorker do
  @moduledoc "The Worker of one Work Item, played by a model in one session of a Harness."
  use Matara.Schema

  alias Matara.Ids
  alias Matara.LlmWorkers.Turn

  schema "llm_workers" do
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :session_id, TypeID, prefix: Ids.session_prefix(), type: :uuid
    field :heard, :integer
    field :started_at, :utc_datetime_usec
    field :ended_at, :utc_datetime_usec
    has_many :turns, Turn

    timestamps(type: :utc_datetime_usec)
  end
end
