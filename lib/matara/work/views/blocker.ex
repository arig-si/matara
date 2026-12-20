defmodule Matara.Work.Views.Blocker do
  @moduledoc false
  use ExOpenApiUtils

  import Ecto.Query
  import Matara.OpenApi

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Work.Events.BlockerCleared
  alias Matara.Work.Events.BlockerRaised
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

  open_api_property(key: :id, schema: id("blk"))
  open_api_property(key: :work_item_id, schema: id("wi"))
  open_api_property(key: :reason, schema: required_text(100))
  open_api_property(key: :detail, schema: nullable(text(20_000)))
  open_api_property(key: :raised_by, schema: text())
  open_api_property(key: :raised_at, schema: timestamp())
  open_api_property(key: :cleared_at, schema: nullable(timestamp()))

  @fields ~w(id work_item_id reason detail raised_by raised_at cleared_at)a

  open_api_schema(
    title: "Blocker",
    description: "Something that keeps a Work Item from going on.",
    properties: @fields,
    required: @fields
  )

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
        raised_at: event.raised_at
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
        cleared_at: event.cleared_at
      ]
    )
  end

  def project(multi, _event), do: multi
end
