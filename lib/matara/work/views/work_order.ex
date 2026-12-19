defmodule Matara.Work.Views.WorkOrder do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query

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
  end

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
