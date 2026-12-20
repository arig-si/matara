defmodule Matara.Work.Views.WorkItemAttachment do
  @moduledoc false

  use ExOpenApiUtils

  import Matara.OpenApi

  alias Ecto.Multi
  alias Matara.Ids
  alias Matara.Work.Events.WorkItemCreated
  alias Matara.Work.Events.WorkItemReturned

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

  def project(multi, %WorkItemCreated{} = event),
    do: insert(multi, event, event.attachments, "input", 1)

  def project(multi, %WorkItemReturned{} = event),
    do: insert(multi, event, event.attachments ++ event.bundles, "returned", event.attempt)

  def project(multi, _event), do: multi

  defp insert(multi, _event, [], _kind, _attempt), do: multi

  defp insert(multi, event, attachments, kind, attempt) do
    rows =
      attachments
      |> Enum.with_index()
      |> Enum.map(fn {attachment, position} ->
        %{
          work_item_id: event.work_item_id,
          kind: kind,
          attempt: attempt,
          position: position,
          work_order_id: event.work_order_id,
          label: attachment.label,
          url: attachment.url,
          file_sha256: attachment.file_sha256
        }
      end)

    Multi.insert_all(multi, {__MODULE__, event.work_item_id, kind, attempt}, __MODULE__, rows,
      on_conflict: :nothing,
      conflict_target: [:work_item_id, :kind, :attempt, :position]
    )
  end
end
