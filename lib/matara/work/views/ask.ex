defmodule Matara.Work.Views.Ask do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Work.Events.AskAnswered
  alias Matara.Work.Events.AskAsked
  alias Matara.Work.Events.AskClosed
  alias Matara.Work.Text
  alias Matara.Work.Views.WorkOrder

  @primary_key {:id, TypeID, prefix: Ids.ask_prefix(), type: :uuid}
  schema "ask_views" do
    belongs_to :work_order, WorkOrder, define_field: false
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :asking_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :asking_station_id, Ecto.UUID
    field :asked_to_kind, Ecto.Enum, values: [:user, :station]
    field :asked_to_id, Ecto.UUID
    field :asked_to_work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    belongs_to :text, Text, type: Ecto.UUID
    field :wait, :boolean
    field :regarding_id, TypeID, prefix: Ids.ask_prefix(), type: :uuid
    field :state, Ecto.Enum, values: [:open, :answered, :closed], default: :open
    belongs_to :answer_text, Text, type: Ecto.UUID
    field :answered_by_user_id, Ecto.UUID
    field :answered_at, :utc_datetime_usec
    field :close_reason, Ecto.Enum, values: [:accepted, :cancelled]
    field :asked_at, :utc_datetime_usec
  end

  def project(multi, %AskAsked{} = event) do
    Multi.insert(
      multi,
      {__MODULE__, event.ask_id, :asked},
      %__MODULE__{
        id: event.ask_id,
        work_order_id: event.work_order_id,
        work_item_id: event.work_item_id,
        asking_work_item_id: event.asking_work_item_id,
        asking_station_id: event.asking_station_id,
        asked_to_kind: event.asked_to_kind,
        asked_to_id: event.asked_to_id,
        asked_to_work_item_id: event.asked_to_work_item_id,
        text_id: event.text_id,
        wait: event.wait,
        regarding_id: event.regarding_id,
        asked_at: DateTime.utc_now()
      },
      on_conflict: :nothing,
      conflict_target: :id
    )
  end

  def project(multi, %AskAnswered{} = event) do
    set(multi, event, :answered,
      state: :answered,
      answer_text_id: event.answer_text_id,
      answered_by_user_id: event.answered_by_user_id,
      answered_at: DateTime.utc_now()
    )
  end

  def project(multi, %AskClosed{} = event),
    do: set(multi, event, :closed, state: :closed, close_reason: event.reason)

  def project(multi, _event), do: multi

  defp set(multi, event, step, changes) do
    Multi.update_all(
      multi,
      {__MODULE__, event.ask_id, step},
      from(ask in __MODULE__, where: ask.id == ^event.ask_id),
      set: changes
    )
  end
end
