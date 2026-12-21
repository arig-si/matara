defmodule Matara.Work.Views.WorkItem do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

  alias Matara.Work.Events.WorkItemAccepted
  alias Matara.Work.Events.WorkItemAmended
  alias Matara.Work.Events.WorkItemBudgetChanged
  alias Matara.Work.Events.WorkItemCancelled
  alias Matara.Work.Events.WorkItemCommitted
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemPaused
  alias Matara.Work.Events.WorkItemPushedBack
  alias Matara.Work.Events.WorkItemRejected
  alias Matara.Work.Events.WorkItemResumed
  alias Matara.Work.Events.WorkItemReturned
  alias Matara.Work.Events.WorkItemSpendReported
  alias Matara.Work.Events.WorkItemWorkerAssigned
  alias Matara.Work.Text
  alias Matara.Work.Views.Blocker
  alias Matara.Work.Views.WorkItemAttachment
  alias Matara.Work.Views.WorkOrder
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
    field :profile, :string
    field :worker, :string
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

  open_api_property(key: :profile, schema: nullable(%{text(64) | pattern: "^[a-z][a-z0-9-]*$"}))
  open_api_property(key: :budget_nano, schema: integer(1))
  open_api_property(key: :own_spend_nano, schema: integer(0))
  open_api_property(key: :spent_nano, schema: integer(0))
  open_api_property(key: :state, schema: enum(Enum.map(WorkItemState.values(), &to_string/1)))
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

  @fields ~w(id work_order_id parent_id station_id customer_station_id title acceptance profile
             budget_nano own_spend_nano spent_nano state attempt push_back_count returned_attempt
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

  def project(multi, %WorkItemCreated{} = event) do
    Multi.insert(
      multi,
      {__MODULE__, event.work_item_id, :created},
      %__MODULE__{
        id: event.work_item_id,
        work_order_id: event.work_order_id,
        parent_id: event.parent_id,
        station_id: event.station_id,
        customer_station_id: event.customer_station_id,
        title: event.title,
        request_text_id: event.request_text_id,
        acceptance_text_id: event.acceptance_text_id,
        profile: event.profile,
        budget_nano: event.budget_nano,
        state: to_string(event.state),
        created_at: event.created_at,
        state_changed_at: event.created_at
      },
      on_conflict: :nothing,
      conflict_target: :id
    )
  end

  def project(multi, %WorkItemCommitted{} = event),
    do:
      set(multi, event, :committed, event.committed_at,
        state: to_string(event.state),
        commitment_text_id: event.understanding_text_id
      )

  def project(multi, %WorkItemPushedBack{} = event),
    do:
      set(multi, event, :pushed_back, event.pushed_back_at,
        state: to_string(event.state),
        push_back_count: event.round
      )

  def project(multi, %WorkItemAmended{} = event) do
    edits =
      event
      |> Map.take([:title, :request_text_id, :acceptance_text_id])
      |> Enum.reject(fn {_field, value} -> is_nil(value) end)

    reset = if event.rounds_reset, do: [push_back_count: 0, commitment_text_id: nil], else: []
    changes = [state: to_string(event.state)] ++ edits ++ reset
    set(multi, event, :amended, event.amended_at, changes)
  end

  def project(multi, %WorkItemReturned{} = event) do
    set(multi, event, :returned, event.returned_at,
      state: to_string(event.state),
      result_text_id: event.result_text_id,
      returned_attempt: event.attempt
    )
  end

  def project(multi, %WorkItemAccepted{} = event),
    do:
      set(multi, event, :accepted, event.accepted_at,
        state: to_string(event.state),
        ended_at: event.accepted_at
      )

  def project(multi, %WorkItemRejected{} = event),
    do:
      set(multi, event, :rejected, event.rejected_at,
        state: to_string(event.state),
        attempt: event.attempt + 1
      )

  def project(multi, %WorkItemCancelled{} = event),
    do:
      set(multi, event, :cancelled, event.cancelled_at,
        state: to_string(event.state),
        ended_at: event.cancelled_at
      )

  def project(multi, %WorkItemSpendReported{} = event) do
    multi
    |> Multi.update_all(
      {__MODULE__, event.work_item_id, :spend_reported},
      from(item in __MODULE__, where: item.id == ^event.work_item_id),
      inc: [own_spend_nano: event.amount_nano]
    )
    |> Multi.update_all(
      {__MODULE__, event.work_item_id, :spent},
      from(item in __MODULE__,
        join:
          line in fragment(
            """
            (WITH RECURSIVE line(id, parent_id) AS (
              SELECT id, parent_id FROM work_item_views WHERE id = ?
              UNION ALL
              SELECT parent.id, parent.parent_id FROM work_item_views parent
              JOIN line ON parent.id = line.parent_id
            )
            SELECT id FROM line)
            """,
            type(^event.work_item_id, item.id)
          ),
        on: line.id == item.id
      ),
      inc: [spent_nano: event.amount_nano]
    )
  end

  def project(multi, %WorkItemBudgetChanged{} = event),
    do: set(multi, event, :budget_changed, nil, budget_nano: event.new_nano)

  def project(multi, %WorkItemPaused{} = event),
    do: set(multi, event, :paused, event.paused_at, state: to_string(event.state))

  def project(multi, %WorkItemResumed{} = event),
    do: set(multi, event, :resumed, event.resumed_at, state: to_string(event.state))

  def project(multi, %WorkItemWorkerAssigned{} = event),
    do: set(multi, event, :worker_assigned, nil, worker: event.worker)

  def project(multi, _event), do: multi

  defp set(multi, event, step, at, changes) do
    changes =
      if Keyword.has_key?(changes, :state),
        do: changes ++ [state_changed_at: at],
        else: changes

    Multi.update_all(
      multi,
      {__MODULE__, event.work_item_id, step},
      from(item in __MODULE__, where: item.id == ^event.work_item_id),
      set: changes
    )
  end
end
