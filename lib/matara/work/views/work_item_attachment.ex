defmodule Matara.Work.Views.WorkItemAttachment do
  @moduledoc false

  use Matara.Schema, :view
  use Matara.OpenApi

  @primary_key false
  schema "work_item_attachment_views" do
    field :work_item_id, TypeID,
      prefix: Ids.work_item_prefix(),
      type: :uuid,
      primary_key: true

    field :kind, :string, primary_key: true
    field :attempt, :integer, primary_key: true
    field :position, :integer, primary_key: true
    field :work_order_id, TypeID, prefix: Ids.work_order_prefix(), type: :uuid
    field :bundle, :boolean, default: false
    field :label, :string
    field :url, :string
    field :file_sha256, :string
  end

  open_api_property(key: :label, schema: required_text(200))

  open_api_property(
    key: :url,
    schema: %{text(2_048) | format: :uri, description: "An absolute HTTP or HTTPS URL."}
  )

  open_api_property(
    key: :file_sha256,
    schema: %{text() | minLength: 64, maxLength: 64, pattern: "^[0-9a-f]{64}$"}
  )

  open_api_schema(
    title: "WorkItemAttachment",
    description: "A labelled URL or File given to a Work Item.",
    properties: [:label, :url, :file_sha256],
    required: [:label]
  )
end
