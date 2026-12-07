defmodule Matara.Work.Views.WorkItemAttachment do
  @moduledoc """
  What is attached to a Work Item: the attachments it was created with, of kind
  `input`, and those it returned in each attempt, of kind `returned`, where the
  bundles of a root Work Item's deliverable Repositories follow what its runner
  attached. A row refers to a File of the Floor by its digest, or to a URL.
  """

  use Ecto.Schema

  alias Ecto.Multi
  alias Matara.Work.Events.{WorkItemCreated, WorkItemReturned}
  alias Matara.Work.Ids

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
