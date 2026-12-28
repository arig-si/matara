defmodule Matara.Work.Views.WorkItem do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

  alias Matara.Work.Text
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItemAttachment
  alias Matara.Work.Views.WorkOrder
  alias Matara.Work.WorkerState
  alias Matara.Work.WorkItemState

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_views" do
    belongs_to :work_order, WorkOrder, define_field: false
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :parent_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :station_id, Ecto.UUID
    field :customer_station_id, Ecto.UUID
    field :title, :string
    belongs_to :request_text, Text, type: Ecto.UUID
    belongs_to :acceptance_text, Text, type: Ecto.UUID
    field :worker, :string
    field :worker_reference, :string
    field :worker_state, Ecto.Enum, values: WorkerState.values(), default: :waiting
    field :worker_state_changed_at, :utc_datetime_usec
    field :budget_nano, :integer
    field :own_spend_nano, :integer, default: 0
    field :spent_nano, :integer, default: 0
    field :state, :string
    field :attempt, :integer, default: 1
    field :push_back_count, :integer, default: 0
    belongs_to :commitment_text, Text, type: Ecto.UUID
    belongs_to :result_text, Text, type: Ecto.UUID
    field :returned_attempt, :integer
    field :ended_at, :utc_datetime_usec
    field :created_at, :utc_datetime_usec
    field :state_changed_at, :utc_datetime_usec

    has_many :attachments, WorkItemAttachment, foreign_key: :work_item_id

    has_many :blockers, Blocker,
      foreign_key: :work_item_id,
      where: [cleared_at: nil],
      preload_order: [asc: :raised_at]

    field :input_attachments, {:array, :any}, virtual: true
    field :returned_attachments, {:array, :any}, virtual: true
  end

  @attachments %{
    array(Matara.OpenApiSchema.WorkItemAttachmentResponse)
    | maxItems: 100
  }

  open_api_property(key: :id, schema: id("wi"))
  open_api_property(key: :work_order_id, schema: id("wo"))
  open_api_property(key: :parent_id, schema: nullable(id("wi")))
  open_api_property(key: :station_id, schema: uuid())
  open_api_property(key: :customer_station_id, schema: nullable(uuid()))
  open_api_property(key: :title, schema: required_text(1_000))
  open_api_property(key: :request, schema: required_text(100_000), source: [:request_text, :body])

  open_api_property(
    key: :acceptance,
    schema: nullable(text(100_000)),
    source: [:acceptance_text, :body]
  )

  open_api_property(key: :budget_nano, schema: integer(1))
  open_api_property(key: :own_spend_nano, schema: integer(0))
  open_api_property(key: :spent_nano, schema: integer(0))
  open_api_property(key: :state, schema: enum(Enum.map(WorkItemState.values(), &to_string/1)))

  open_api_property(
    key: :worker_state,
    schema: %{
      nullable(enum(Enum.map(WorkerState.values(), &to_string/1)))
      | description:
          "Whether the Work Item waits for a Worker, has one assigned, or has one working on it. " <>
            "Null once the Work Item ended."
    }
  )

  open_api_property(key: :attempt, schema: integer(1))
  open_api_property(key: :push_back_count, schema: integer(0))
  open_api_property(key: :returned_attempt, schema: nullable(integer(1)))

  open_api_property(
    key: :commitment,
    schema: nullable(text(100_000)),
    source: [:commitment_text, :body]
  )

  open_api_property(key: :result, schema: nullable(text()), source: [:result_text, :body])
  open_api_property(key: :attachments, schema: @attachments, source: :input_attachments)
  open_api_property(key: :returned_attachments, schema: @attachments)

  open_api_property(
    key: :blockers,
    schema: %{
      array(Matara.OpenApiSchema.BlockerResponse)
      | description: "The open Blockers of the Work Item."
    }
  )

  open_api_property(key: :created_at, schema: timestamp())
  open_api_property(key: :state_changed_at, schema: timestamp())

  @fields ~w(id work_order_id parent_id station_id customer_station_id title acceptance
             budget_nano own_spend_nano spent_nano state worker_state attempt push_back_count returned_attempt
             commitment result attachments returned_attachments blockers)a

  open_api_schema(
    title: "WorkItem",
    description: "A Work Item.",
    properties: @fields,
    required: @fields
  )

  open_api_schema(
    title: "WorkItemListEntry",
    description: "A Work Item in a list.",
    properties: @fields ++ [:created_at, :state_changed_at],
    required: @fields ++ [:created_at, :state_changed_at]
  )

  open_api_schema(
    title: "WorkItemDetail",
    description: "A Work Item with its request.",
    properties: @fields ++ [:request],
    required: @fields ++ [:request]
  )

  @child ~w(id parent_id station_id title state budget_nano spent_nano)a

  open_api_schema(
    title: "ChildWorkItem",
    description: "A child Work Item as its parent lists it.",
    properties: @child,
    required: @child
  )

  def derive(%__MODULE__{attachments: attachments} = item) when is_list(attachments) do
    %{
      item
      | input_attachments: attachments(attachments, "input", 1),
        returned_attachments: attachments(attachments, "returned", item.returned_attempt)
    }
  end

  def derive(item), do: item

  defp attachments(attachments, kind, attempt),
    do: for(a <- attachments, a.kind == kind and a.attempt == attempt, do: a)
end
