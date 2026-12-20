defmodule Matara.Runtime.Views.ApprovalHistoryEntry do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

  @kinds ~w(approval_request_raised approval_request_answered approval_request_closed
            approval_untranslatable)

  def kinds, do: @kinds

  @primary_key {:seq, :id, autogenerate: true}
  schema "approval_history_entries" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :at, :utc_datetime_usec
    field :kind, :string
    field :actor, :map
    field :detail, :map, default: %{}
  end

  history_entry_properties(@kinds)

  open_api_property(key: :detail, schema: free_object())

  @fields ~w(seq at kind actor work_order_id work_item_id detail)a

  open_api_schema(
    title: "ApprovalHistoryEntry",
    description: "An entry in the approval history of a Work Order.",
    properties: @fields,
    required: @fields
  )
end
