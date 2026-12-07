defmodule Matara.Work.Views.WorkItem do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query

  alias Ecto.Multi

  alias Matara.Work.Events.{
    WorkItemAccepted,
    WorkItemAmended,
    WorkItemCancelled,
    WorkItemCommitted,
    WorkItemCreated,
    WorkItemPushedBack,
    WorkItemRejected,
    WorkItemReturned
  }

  alias Matara.Work.Ids

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_views" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :parent_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :station_id, Ecto.UUID
    field :customer_station_id, Ecto.UUID
    field :title, :string
    field :request, :string
    field :acceptance, :string
    field :profile, :string
    field :budget_nano, :integer
    field :state, :string, default: "in_handoff"
    field :attempt, :integer, default: 1
    field :push_back_count, :integer, default: 0
    field :commitment, :string
    field :result, :string
    field :returned_attempt, :integer
  end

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
        request: event.request,
        acceptance: event.acceptance,
        profile: event.profile,
        budget_nano: event.budget_nano
      },
      on_conflict: :nothing,
      conflict_target: :id
    )
  end

  def project(multi, %WorkItemCommitted{} = event),
    do: set(multi, event, :committed, state: "in_work", commitment: event.understanding)

  def project(multi, %WorkItemPushedBack{} = event),
    do: set(multi, event, :pushed_back, state: "pushed_back", push_back_count: event.round)

  def project(multi, %WorkItemAmended{} = event) do
    edits =
      event
      |> Map.take([:title, :request, :acceptance])
      |> Enum.reject(fn {_field, value} -> is_nil(value) end)

    reset = if event.rounds_reset, do: [push_back_count: 0, commitment: nil], else: []
    set(multi, event, :amended, [state: "in_handoff"] ++ edits ++ reset)
  end

  def project(multi, %WorkItemReturned{} = event) do
    set(multi, event, :returned,
      state: "in_review",
      result: event.result,
      returned_attempt: event.attempt
    )
  end

  def project(multi, %WorkItemAccepted{} = event),
    do: set(multi, event, :accepted, state: "accepted")

  def project(multi, %WorkItemRejected{} = event),
    do: set(multi, event, :rejected, state: "in_work", attempt: event.attempt + 1)

  def project(multi, %WorkItemCancelled{} = event),
    do: set(multi, event, :cancelled, state: "cancelled")

  def project(multi, _event), do: multi

  defp set(multi, event, step, changes) do
    Multi.update_all(
      multi,
      {__MODULE__, event.work_item_id, step},
      from(item in __MODULE__, where: item.id == ^event.work_item_id),
      set: changes
    )
  end
end
