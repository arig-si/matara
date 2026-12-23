defmodule Matara.Work.Views.WorkOrder do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

  alias Matara.Ids
  alias Matara.OpenApiSchema.WorkItemListEntryResponse
  alias Matara.Work.Views.Ask
  alias Matara.Work.Views.WorkItem

  @primary_key {:id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid}
  schema "work_order_views" do
    field :floor_id, TypeID, prefix: Ids.floor_prefix(), type: :uuid
    field :revision_id, TypeID, prefix: Ids.revision_prefix(), type: :uuid
    field :customer_id, Ecto.UUID
    field :due_on, :date
    field :status, :string
    field :submitted_by_user_id, Ecto.UUID
    field :root_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid

    has_many :work_items, WorkItem, preload_order: [asc: :id]
    has_many :asks, Ask, preload_order: [asc: :id]
    has_one :root_work_item, WorkItem, foreign_key: :id, references: :root_work_item_id

    field :submitted_by, :map, virtual: true
  end

  open_api_property(key: :id, schema: id("wo"))
  open_api_property(key: :revision_id, schema: id(Ids.revision_prefix()))
  open_api_property(key: :floor_id, schema: id(Ids.floor_prefix()))
  open_api_property(key: :root_work_item_id, schema: id("wi"))
  open_api_property(key: :root_work_item, schema: WorkItemListEntryResponse)
  open_api_property(key: :submitted_by, schema: object(%{kind: enum(["user"]), id: uuid()}))
  open_api_property(key: :customer_id, schema: nullable(uuid()))
  open_api_property(key: :due_on, schema: nullable(date()))

  @fields ~w(id revision_id floor_id root_work_item_id root_work_item submitted_by customer_id due_on)a

  open_api_schema(
    title: "WorkOrder",
    description: "A Work Order with its root Work Item.",
    properties: @fields,
    required: @fields
  )

  def derive(%__MODULE__{} = work_order) do
    %{
      work_order
      | submitted_by: %{kind: "user", id: work_order.submitted_by_user_id},
        root_work_item: WorkItem.derive(work_order.root_work_item),
        work_items: derive_all(work_order.work_items)
    }
  end

  defp derive_all(items) when is_list(items), do: Enum.map(items, &WorkItem.derive/1)
  defp derive_all(items), do: items
end
