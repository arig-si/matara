defmodule Matara.Work.Views.WorkOrder do
  @moduledoc false
  use ExOpenApiUtils

  import Ecto.Query
  import Matara.OpenApi

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Work.Events.WorkOrderCreated
  alias Matara.Work.Events.WorkOrderSubmitted
  alias Matara.Work.Views.Ask
  alias Matara.Work.Views.WorkItem

  @primary_key {:id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid}
  schema "work_order_views" do
    field :floor_id, Ecto.UUID
    field :revision_id, Ecto.UUID
    field :customer_id, Ecto.UUID
    field :due_on, :date
    field :status, :string
    field :submitted_by_user_id, Ecto.UUID
    field :root_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid

    has_many :work_items, WorkItem, preload_order: [asc: :id]
    has_many :asks, Ask, preload_order: [asc: :id]
    has_one :root_work_item, WorkItem, foreign_key: :id, references: :root_work_item_id

    field :submitted_by, :map, virtual: true
    field :approval_waiting, :boolean, virtual: true
  end

  open_api_property(key: :id, schema: id("wo"))
  open_api_property(key: :revision_id, schema: uuid())
  open_api_property(key: :floor_id, schema: uuid())
  open_api_property(key: :root_work_item_id, schema: id("wi"))
  open_api_property(key: :title, schema: required_text(1_000), source: [:root_work_item, :title])
  open_api_property(key: :created_at, schema: timestamp(), source: [:root_work_item, :created_at])

  open_api_property(
    key: :submitted_by,
    schema: object(%{kind: enum(["user"]), id: uuid()})
  )

  open_api_property(key: :state, schema: work_item_state(), source: [:root_work_item, :state])

  open_api_property(
    key: :blocked,
    schema: %{boolean() | description: "Whether the root Work Item has an open Blocker."},
    source: [:root_work_item, :blocked]
  )

  open_api_property(
    key: :budget_nano,
    schema: integer(1),
    source: [:root_work_item, :budget_nano]
  )

  open_api_property(key: :spent_nano, schema: integer(0), source: [:root_work_item, :spent_nano])
  open_api_property(key: :customer_id, schema: nullable(uuid()))
  open_api_property(key: :due_on, schema: nullable(date()))

  open_api_property(
    key: :request,
    schema: required_text(100_000),
    source: [:root_work_item, :request_text, :body]
  )

  open_api_property(
    key: :acceptance,
    schema: nullable(text(100_000)),
    source: [:root_work_item, :acceptance_text, :body]
  )

  open_api_property(key: :approval_waiting, schema: boolean())

  @fields ~w(id revision_id floor_id root_work_item_id title created_at submitted_by state blocked
             budget_nano spent_nano customer_id due_on)a

  open_api_schema(
    title: "WorkOrder",
    description: "A Work Order, with the state of its root Work Item.",
    properties: @fields,
    required: @fields
  )

  open_api_schema(
    title: "WorkOrderDetail",
    description:
      "A Work Order with its request, its acceptance and whether an Approval Request waits in it.",
    properties: @fields ++ [:request, :acceptance, :approval_waiting],
    required: @fields ++ [:request, :acceptance, :approval_waiting]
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

  def project(multi, %WorkOrderCreated{} = event) do
    Multi.insert(
      multi,
      {__MODULE__, event.work_order_id, :created},
      %__MODULE__{
        id: event.work_order_id,
        floor_id: event.floor_id,
        revision_id: event.revision_id,
        customer_id: event.customer_id,
        due_on: event.due_on,
        status: "created"
      },
      on_conflict: :nothing,
      conflict_target: :id
    )
  end

  def project(multi, %WorkOrderSubmitted{} = event) do
    Multi.update_all(
      multi,
      {__MODULE__, event.work_order_id, :submitted},
      by_id(event.work_order_id),
      set: [
        status: "submitted",
        submitted_by_user_id: event.submitted_by_user_id,
        root_work_item_id: event.root_work_item_id
      ]
    )
  end

  def project(multi, _event), do: multi

  defp by_id(id), do: from(work_order in __MODULE__, where: work_order.id == ^id)
end
