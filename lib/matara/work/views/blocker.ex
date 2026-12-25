defmodule Matara.Work.Views.Blocker do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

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

  open_api_property(
    key: :raised_by,
    schema: %{text() | description: "The Worker that raised it, as `worker:<work item id>`."}
  )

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
end
