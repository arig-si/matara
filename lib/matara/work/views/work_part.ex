defmodule Matara.Work.Views.WorkPart do
  @moduledoc false
  use Matara.Schema, :view
  use Matara.OpenApi

  alias Matara.Work.WorkPartState

  @primary_key false
  schema "work_part_views" do
    field :work_item_id, TypeID,
      prefix: Ids.work_item_prefix(),
      type: :uuid,
      primary_key: true

    field :key, :string, primary_key: true
    field :position, :integer
    field :title, :string
    field :state, :string
    field :depends_on, {:array, :string}
  end

  open_api_property(key: :key, schema: required_text(64))
  open_api_property(key: :title, schema: required_text(1_000))
  open_api_property(key: :state, schema: enum(WorkPartState.value_strings()))
  open_api_property(key: :depends_on, schema: array(required_text(64)))

  @fields ~w(key title state depends_on)a

  open_api_schema(
    title: "WorkPart",
    description: "A step a Worker plans toward the result of its Work Item.",
    properties: @fields,
    required: @fields
  )
end
