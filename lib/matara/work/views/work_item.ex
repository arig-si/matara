defmodule Matara.Work.Views.WorkItem do
  @moduledoc false
  use Ecto.Schema

  alias Ecto.Multi
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Ids

  @primary_key {:id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid}
  schema "work_item_views" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :station_id, Ecto.UUID
    field :title, :string
    field :request, :string
    field :acceptance, :string
    field :profile, :string
    field :budget_nano, :integer
  end

  def project(multi, %WorkItemCreated{} = event) do
    Multi.insert(
      multi,
      {__MODULE__, event.work_item_id, :created},
      %__MODULE__{
        id: event.work_item_id,
        work_order_id: event.work_order_id,
        station_id: event.station_id,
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

  def project(multi, _event), do: multi
end
