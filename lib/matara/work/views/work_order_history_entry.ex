defmodule Matara.Work.Views.WorkOrderHistoryEntry do
  @moduledoc false
  use Ecto.Schema

  alias Matara.Work.Ids
  alias Matara.Work.Text

  @primary_key {:seq, :id, autogenerate: true}
  schema "work_order_history_entries" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :at, :utc_datetime_usec
    field :kind, :string
    field :actor, :map
    field :from_state, :string
    field :to_state, :string
    field :detail, :map, default: %{}
    belongs_to :ask_text, Text, type: Ecto.UUID
    belongs_to :answer_text, Text, type: Ecto.UUID
    belongs_to :reason_text, Text, type: Ecto.UUID
    belongs_to :reasons_text, Text, type: Ecto.UUID
    belongs_to :reply_text, Text, type: Ecto.UUID
    belongs_to :request_text, Text, type: Ecto.UUID
    belongs_to :acceptance_text, Text, type: Ecto.UUID
    belongs_to :result_text, Text, type: Ecto.UUID
    belongs_to :understanding_text, Text, type: Ecto.UUID
  end
end
