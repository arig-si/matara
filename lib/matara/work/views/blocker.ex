defmodule Matara.Work.Views.Blocker do
  @moduledoc false
  use Ecto.Schema

  import Ecto.Query

  alias Ecto.Multi
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
  alias Matara.Work.Ids
  alias Matara.Work.Text

  @primary_key {:id, TypeID, prefix: Ids.blocker_prefix(), type: :uuid}
  schema "blocker_views" do
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :work_item_id, TypeID, prefix: Ids.work_item_prefix(), type: :uuid
    field :reason, :string
    field :detail, :string
    field :raised_by, :string
    field :raised_at, :utc_datetime_usec
    field :cleared_by_user_id, Ecto.UUID
    field :cleared_by, :string
    belongs_to :clear_reason_text, Text, type: Ecto.UUID
    field :cleared_at, :utc_datetime_usec
  end

  def open(query \\ __MODULE__), do: where(query, [blocker], is_nil(blocker.cleared_at))

  def project(multi, %BlockerRaised{} = event) do
    Multi.insert(
      multi,
      {__MODULE__, event.blocker_id, :raised},
      %__MODULE__{
        id: event.blocker_id,
        work_order_id: event.work_order_id,
        work_item_id: event.work_item_id,
        reason: event.reason,
        detail: event.detail,
        raised_by: event.raised_by,
        raised_at: DateTime.utc_now()
      },
      on_conflict: :nothing,
      conflict_target: :id
    )
  end

  def project(multi, %BlockerCleared{} = event) do
    Multi.update_all(
      multi,
      {__MODULE__, event.blocker_id, :cleared},
      from(blocker in __MODULE__, where: blocker.id == ^event.blocker_id),
      set: [
        cleared_by_user_id: event.cleared_by_user_id,
        cleared_by: event.cleared_by,
        clear_reason_text_id: event.reason_text_id,
        cleared_at: DateTime.utc_now()
      ]
    )
  end

  def project(multi, _event), do: multi
end
